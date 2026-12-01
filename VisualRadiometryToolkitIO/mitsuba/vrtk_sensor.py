"""The Mitsuba 3 sensor of a Visual Radiometry Toolkit radiometric camera.

The sensor ``vrtk_radiometric`` reads a ``vrtk/radiometric_camera/v1.0`` file -- the model parameters of a
``RadiometricCameraModel`` that VisualRadiometryToolkitIO's ``save(path, camera)`` writes -- and generates the camera's
rays as VisualRadiometryToolkitCore evaluates them:

    p     = crop_offset + position_sample * crop_size          the sensor position, COLMAP pixels of [0, W] x [0, H]
    â     = square_to_uniform_disk_concentric(aperture_sample)  a point of the unit disc
    a     = r (â_x, â_y, 0)                                     the aperture point, metres, camera frame (z = 0)
    d̂(p)  = π⁻¹(p) / |π⁻¹(p)|                                    the unit chief direction of the geometric camera
    t̂(p)  = a₁ + a_x p_x + a_y p_y + Σᵢ wᵢ U(p, pᵢ)              the inverse focus distance (thin plate spline, 1/m)
    d     = (d̂ − t̂ a) / |d̂ − t̂ a|                               the ray direction (``aperture_direction``)
    ray   = (to_world(s·a), to_world(d))                        ``world_ray``; s the scene units per metre
    weight = V(p)                                               the vignetting

Sampling p uniformly over a pixel (a box pixel filter) and â uniformly over the unit disc, the pixel's estimate is
the mean of V(p) L(ray) over the pixel and the aperture: the flux of VisualRadiometryToolkitCore's image formation,
Φ = (1/π) ∫_pixel V(p) ∫_disc L dâ dp (the r² of the aperture integral cancels against its normalisation).

The camera frame is the computer-vision one: x right, y down, z forward. The sensor's ``to_world`` is the camera's
pose, camera -> world, in that frame (it is NOT the frame of Mitsuba's ``perspective`` sensor, whose x points left and
y up). The camera's lengths are metres; ``scene_units_per_metre`` (default 1) states the scene's unit.

The evaluation is a second implementation of VisualRadiometryToolkitCore's: the one approved exception to the
toolkit's one-implementation rule. It evaluates in double precision (Dr.Jit ``Float64``) in the operations and order of
the Julia code, and VisualRadiometryToolkitIO's test ``mitsuba sensor: per-pixel cross-check`` compares it ray by ray
with VisualRadiometryToolkitCore on a grid of sensor positions and aperture samples. Every model parameter (the lens
controls, the focus surface's nodal values, the vignetting's control points, the aperture radius) is a Dr.Jit array
reachable through ``mi.traverse`` (``params.update()`` changes the rays). The rays are differentiable in them, and so
is a render with the ``path`` and ``direct_projective`` integrators (automatic differentiation through the whole render),
in every parameter group. The radiative backpropagation integrators generate their rays with gradients suspended and do
not differentiate the camera: ``prb`` and ``prb_basic`` raise when a camera parameter's gradient is enabled, and
``prbvolpath`` drops the lens's, aperture's and focus surface's gradients and doubles the vignetting's. They differentiate
the scene with the camera fixed. ``selftest.py`` checks all of it against finite differences (the radiative
backpropagation behaviour is pinned, so a Mitsuba that changes it is seen).

The focus surface is evaluated from the record's ``system`` without solving one; the sensor verifies it on reading (every
surface it gives interpolates its nodal values and meets the thin plate spline's side conditions, to 1e-9 of the
entries' scale) and refuses a system that is not its nodes'.

The film's reconstruction filter must be the box filter (``{"type": "box"}``, no border): a pixel is its footprint's
mean; another filter is refused. Its ray differentials (``sample_ray_differential``) are the rays of the sensor positions
one pixel to the right and one pixel down, from the same aperture point: a pixel's footprint, with a film crop or without
(Mitsuba's default steps 1/film size in the crop's sample space: crop size / film size pixels). It has no ``sample_direction``/``eval``:
integrators that connect paths to the sensor (the particle tracer, bidirectional methods) do not work with it.

Supported geometric cameras: a spline lens (VisualGeometryToolkitCore's ``SplineLens``) and the plain perspective
lens (a pinhole, lens record ``{"perspective": []}``); any other lens record is refused by name, and so is any key the
sensor does not read. Variants: the JIT variants (``llvm_ad_*``, ``cuda_ad_*``).

Usage::

    import mitsuba as mi
    mi.set_variant("llvm_ad_rgb")
    import vrtk_sensor; vrtk_sensor.register()
    sensor = {"type": "vrtk_radiometric", "filename": "camera.json", "to_world": pose,
              "film": {"type": "hdrfilm", "width": W, "height": H, "rfilter": {"type": "box"}}}
"""

import json
import math
import re
from decimal import Decimal

import drjit as dr
import mitsuba as mi

SCHEMA = "vrtk/radiometric_camera/v1.0"
PLUGIN_NAME = "vrtk_radiometric"

# the decimal exponent of each power-of-ten length unit a file may state (VisualGeometryToolkitIO's decimal-exact rule)
_LENGTH_EXPONENT = {"km": 3, "m": 0, "dm": -1, "cm": -2, "mm": -3, "μm": -6, "µm": -6, "um": -6, "nm": -9}


# -----------------------------------------------------------------------------------------------------------------
# The record
# -----------------------------------------------------------------------------------------------------------------

def _float(x):
    """A file number (parsed as a Decimal) as the correctly rounded double, as Julia's JSON reader reads it."""
    return float(x)


def _metres(x, unit):
    """A file length in `unit` as metres, decimal-exact: the exponent shifted, then rounded once."""
    if unit not in _LENGTH_EXPONENT:
        raise ValueError(f"vrtk_radiometric: the length unit {unit!r} is not a power-of-ten unit ({', '.join(_LENGTH_EXPONENT)})")
    return float(Decimal(x).scaleb(_LENGTH_EXPONENT[unit]))


# The keys this reader knows, by place. A key it does not know is refused by name, whatever the file's minor version:
# a later minor's key may be one the evaluation would have to honour, so it is never silently ignored.
_ENVELOPE_KEYS = {"schema", "generator", "units", "conventions", "provenance"}
_BODY_KEYS = {"camera", "aperture", "focus", "vignetting", "spectral_sensitivity"}
_CAMERA_KEYS = {"image_size", "K", "lens", "pitch", "lens_coverage"}    # the pitch and the lens coverage are not read: a
#                                                                         # back-projection reads neither
_SPLINE_KEYS = {"area", "grid_size", "present", "controls", "forward"}   # `forward`, a fitted forward spline: not read
_FOCUS_KEYS = {"type", "nodes", "parameters", "unit", "system"}
_VIGNETTING_KEYS = {"tensor_product": {"type", "degree", "knots_x", "knots_y", "control_points"},
                    "radial": {"type", "degree", "center", "radius", "chart", "control_points"},
                    "log": {"type", "spline"}}


def _known(obj, keys, where):
    unknown = sorted(set(obj) - set(keys))
    if unknown:
        raise ValueError(f"vrtk_radiometric: {where} holds the key(s) {', '.join(unknown)}, which this sensor does not read")


def read_record(path):
    """The parsed `vrtk/radiometric_camera/v1.x` record at `path` (numbers as Decimals): its schema, envelope and keys
    checked (an unknown key, of any minor version, is refused)."""
    with open(path, "r", encoding="utf-8") as f:
        r = json.load(f, parse_float=Decimal)
    schema = r.get("schema")
    if not (isinstance(schema, str) and re.fullmatch(r"vrtk/radiometric_camera/v1\.\d+", schema)):
        raise ValueError(f"vrtk_radiometric: {path} is not a vrtk/radiometric_camera/v1 file (its schema: {schema!r})")
    _known(r, _ENVELOPE_KEYS | _BODY_KEYS, "the record")
    units, conv = r["units"], r["conventions"]
    if units.get("pixel") != "colmap":
        raise ValueError(f"vrtk_radiometric: {path} states the pixel frame {units.get('pixel')!r}; the sensor reads "
                         "COLMAP pixels, as VisualRadiometryToolkitIO's save writes them")
    if conv.get("grid_layout") != "row_major" or int(conv.get("index_base")) != 1 or conv.get("matrix_layout") != "rows":
        raise ValueError(f"vrtk_radiometric: {path}: the sensor reads lattices row-major with 1-based indices and matrices "
                         f"by rows; the file states {conv.get('grid_layout')!r}, {conv.get('index_base')!r}, {conv.get('matrix_layout')!r}")
    _known(r["camera"], _CAMERA_KEYS | {"type", "spline"}, "the camera body")
    _known(r["aperture"], {"radius"}, "the aperture")
    _known(r["focus"], _FOCUS_KEYS, "the focus surface")
    return r


class RadiometricCamera:
    """A radiometric camera's model parameters, read from a `vrtk/radiometric_camera/v1.0` record, and its evaluation.

    `rays(p, a_hat)` is the camera-frame ray of the sensor positions `p` (COLMAP pixels, `mi.Point2d`) from the unit
    disc points `a_hat` (`mi.Point2d`): the aperture point (metres), the unit direction, the vignetting and whether
    the geometric camera images the position. Everything is evaluated in double precision.
    """

    def __init__(self, record):
        self.record = record
        length_unit = record["units"]["length"]
        cam = record["camera"]
        if "type" in cam:
            raise ValueError(f"vrtk_radiometric: the camera body is a {cam['type']!r} camera; the sensor evaluates a "
                             "central camera of a CameraModel (a spline lens or a pinhole)")
        self.width = int(cam["image_size"]["width"])
        self.height = int(cam["image_size"]["height"])
        K = cam["K"]
        fx, fy, cx, cy, sk = (_float(K[k]) for k in ("fx", "fy", "cx", "cy", "skew"))
        # K⁻¹ of the upper-triangular K = [fx s cx; 0 fy cy; 0 0 1]
        self.Kinv = ((1.0 / fx, -sk / (fx * fy), (sk * cy - cx * fy) / (fx * fy)), (0.0, 1.0 / fy, -cy / fy))
        lens = cam["lens"]
        if "spline" in lens and len(lens) == 1:
            self._read_spline_lens(lens["spline"])
        elif lens == {"perspective": []}:
            self.lens_kind = "perspective"
        else:
            raise ValueError(f"vrtk_radiometric: the lens record {json.dumps(lens, default=str)[:120]} is not one the sensor "
                             "evaluates: a spline lens ({\"spline\": …}) or the perspective lens ({\"perspective\": []})")
        self.aperture_radius = dr.opaque(mi.Float64, _metres(record["aperture"]["radius"], length_unit))
        self._read_focus(record["focus"])
        self.vignetting = _read_vignetting(record["vignetting"]) if "vignetting" in record else None
        if record["spectral_sensitivity"] != {"type": "broadband"}:
            raise ValueError("vrtk_radiometric: the spectral sensitivity is the broadband one")

    @classmethod
    def from_file(cls, path):
        return cls(read_record(path))

    # --- the geometric camera ------------------------------------------------------------------------------------
    def _read_spline_lens(self, s):
        self.lens_kind = "spline"
        _known(s, _SPLINE_KEYS, "the spline lens")
        _known(s["controls"], {"direction"}, "the spline lens's controls")
        self.area = tuple(_float(x) for x in s["area"])
        gw, gh = int(s["grid_size"]["width"]), int(s["grid_size"]["height"])
        if len(self.area) != 4 or gw < 4 or gh < 4:
            raise ValueError("vrtk_radiometric: a spline lens is a lattice of at least 4 × 4 controls over a rectangle [x, y, w, h]")
        self.grid = (gh, gw)
        held = [[False] * gw for _ in range(gh)]
        if "present" in s:
            for row, runs in s["present"]:
                for lo, hi in runs:
                    for col in range(int(lo), int(hi) + 1):
                        held[int(row) - 1][col - 1] = True
        else:
            held = [[True] * gw for _ in range(gh)]
        ctl = s["controls"]["direction"]
        cx, cy, cz = [math.nan] * (gw * gh), [math.nan] * (gw * gh), [math.nan] * (gw * gh)
        k = 0
        for i in range(gh):
            for j in range(gw):
                if held[i][j]:
                    c = ctl[k]
                    cx[i * gw + j], cy[i * gw + j], cz[i * gw + j] = _float(c[0]), _float(c[1]), _float(c[2])
                    k += 1
        if k != len(ctl):
            raise ValueError(f"vrtk_radiometric: the spline lens holds {k} nodes and {len(ctl)} controls")
        self.controls = [mi.Float64(cx), mi.Float64(cy), mi.Float64(cz)]
        # (a fitted forward spline, `forward`, is not read: the sensor back-projects)

    def chief_ray(self, p):
        """π⁻¹(p): a spline lens's backward spline's value at K⁻¹p (not normalised, continued past its area; NaN where
        its window holds an absent node), a pinhole's (x, y, 1)."""
        (k11, k12, k13), (k21, k22, k23) = self.Kinv
        x = k11 * p.x + k12 * p.y + k13
        y = k21 * p.x + k22 * p.y + k23
        if self.lens_kind == "perspective":
            return mi.Vector3d(x, y, 1.0)
        ox, oy, ww, wh = self.area
        gh, gw = self.grid
        sx = float(gw - 3) / ww
        sy = float(gh - 3) / wh
        ix, wx = _continued_window(1.0 + sx * (x - ox), gw)
        iy, wy = _continued_window(1.0 + sy * (y - oy), gh)
        out = []
        for C in self.controls:
            acc = None
            for r in range(4):
                base = (iy - 3 + r) * gw            # 0-based row (iy − 3 + r + 1) − 1, as the 1-based window's rows
                row = (wx[0] * dr.gather(mi.Float64, C, base + ix - 3) + wx[1] * dr.gather(mi.Float64, C, base + ix - 2) +
                       wx[2] * dr.gather(mi.Float64, C, base + ix - 1) + wx[3] * dr.gather(mi.Float64, C, base + ix))
                acc = wy[r] * row if acc is None else acc + wy[r] * row
            out.append(acc)
        return mi.Vector3d(out[0], out[1], out[2])

    # --- the focus surface ---------------------------------------------------------------------------------------
    def _read_focus(self, f):
        if f["type"] != "sensor_thin_plate_spline" or f["unit"] != "1/m":
            raise ValueError("vrtk_radiometric: the focus surface is a sensor_thin_plate_spline in 1/m")
        self.focus_nodes = [(_float(n[0]), _float(n[1])) for n in f["nodes"]]
        self.focus_system = [[_float(c) for c in row] for row in f["system"]]
        N = len(self.focus_nodes)
        if N < 3 or len(f["parameters"]) != N or len(self.focus_system) != N + 3 or any(len(r) != N for r in self.focus_system):
            raise ValueError(f"vrtk_radiometric: the focus surface has {N} nodes (at least 3), as many parameters "
                             f"({len(f['parameters'])} given) and an (N + 3) × N system "
                             f"({len(self.focus_system)} rows of {sorted({len(r) for r in self.focus_system})} given)")
        _check_focus_system(self.focus_nodes, self.focus_system)
        self.focus_parameters = mi.Float64([_float(t) for t in f["parameters"]])

    def focus_coefficients(self):
        """(w; a₁, a_x, a_y) = system · t̂: row by row, each sum in the order of the nodal values (width-1 arrays,
        differentiable in the nodal values)."""
        N = len(self.focus_nodes)
        t = [dr.gather(mi.Float64, self.focus_parameters, j) for j in range(N)]
        rows = []
        for r in range(N + 3):
            acc = mi.Float64(0.0)
            for j in range(N):
                acc = acc + self.focus_system[r][j] * t[j]
            rows.append(acc)
        return rows[:N], rows[N:]

    def inverse_focus_distance(self, p):
        """t̂(p), the focus surface's thin plate spline at the sensor position p (1/m)."""
        w, (a1, ax, ay) = self.focus_coefficients()
        s = a1 + ax * p.x + ay * p.y
        for wi, (nx, ny) in zip(w, self.focus_nodes):
            dx = p.x - nx
            dy = p.y - ny
            r2 = dx * dx + dy * dy
            pos = r2 > 0
            s = s + wi * dr.select(pos, r2 * dr.log(dr.select(pos, r2, 1.0)) / 2, 0.0)
        return s

    # --- the camera's rays ---------------------------------------------------------------------------------------
    def rays(self, p, a_hat):
        """The camera-frame rays of the sensor positions `p` from the unit disc points `a_hat` (`mi.Point2d` both):
        (aperture point a in metres, unit direction d, vignetting V(p), valid) -- `valid` false where the geometric
        camera's back-projection is not finite (an absent spline node), its ray then (0, 0, 1).

        Traced with Dr.Jit's fast math off: with it, the CUDA backend divides by a square root through an approximate
        reciprocal square root, about 1e-6 relative in double precision (the flag is read when an operation is traced)."""
        with dr.scoped_set_flag(dr.JitFlag.FastMath, False):
            c = self.chief_ray(p)
            dhat = c / dr.sqrt(c.x * c.x + c.y * c.y + c.z * c.z)
            t = self.inverse_focus_distance(p)
            r = self.aperture_radius
            a = mi.Vector3d(r * a_hat.x, r * a_hat.y, 0.0)
            d = dhat - t * a
            d = d / dr.sqrt(d.x * d.x + d.y * d.y + d.z * d.z)
            valid = dr.isfinite(d.x) & dr.isfinite(d.y) & dr.isfinite(d.z)
            d = dr.select(valid, d, mi.Vector3d(0.0, 0.0, 1.0))
            V = self.vignetting.value(p) if self.vignetting is not None else dr.full(mi.Float64, 1.0, dr.width(p))
        return a, d, V, valid

    # --- the parameters, for mi.traverse -------------------------------------------------------------------------
    def parameters(self):
        out = {"aperture_radius": self.aperture_radius, "focus.parameters": self.focus_parameters}
        if self.lens_kind == "spline":
            for name, C in zip("xyz", self.controls):
                out[f"lens.controls_{name}"] = C
        if self.vignetting is not None:
            out["vignetting.control_points"] = self.vignetting.P
        return out


_SYSTEM_RTOL = 1e-9


def _check_focus_system(nodes, system):
    """Refuse a focus `system` that is not the thin plate spline system of `nodes`. The sensor evaluates the surface from
    the stated system without solving one; the system is the nodes' exactly when every surface it gives interpolates its
    nodal values and its weights meet the side conditions: with A = [U(pᵢ, pⱼ) | 1 xᵢ yᵢ] (N × (N + 3)) and S = system,
    A·S = I and [1 x y]ᵀ·S_w = 0. Each entry is checked against 1e-9 of the sum of its products' sizes (|A|·|S|), the
    scale its rounding has. This verifies the stated system; it does not re-solve it."""
    import numpy as np
    P = np.array(nodes, dtype=np.float64)
    S = np.array(system, dtype=np.float64)
    N = len(P)
    r2 = ((P[:, None, :] - P[None, :, :]) ** 2).sum(axis=2)
    U = np.where(r2 > 0, r2 * np.log(np.where(r2 > 0, r2, 1.0)) / 2, 0.0)
    A = np.hstack([U, np.ones((N, 1)), P])
    side = np.vstack([np.ones(N), P[:, 0], P[:, 1]])
    for what, M, target, scale in (("interpolates its nodal values", A @ S, np.eye(N), np.abs(A) @ np.abs(S)),
                                   ("meets the side conditions", side @ S[:N], np.zeros((3, N)), np.abs(side) @ np.abs(S[:N]))):
        bad = np.abs(M - target) > _SYSTEM_RTOL * scale
        if bad.any() or not np.isfinite(M).all():
            i, k = np.argwhere(bad | ~np.isfinite(M))[0]
            raise ValueError(f"vrtk_radiometric: the focus surface's `system` is not the spline system of its nodes: the surface "
                             f"of nodal value {k + 1} {what} only to {abs(M[i, k] - target[i, k]):.3e} at entry {i + 1}, "
                             f"more than {_SYSTEM_RTOL} of its scale {scale[i, k]:.3e}")


def _continued_window(g, n):
    """The window of the lattice coordinate `g` on an axis of `n` controls, continued past the lattice: the window
    index (1-based, clamped to [3, n − 1]) as a 0-based UInt32 and the four cubic B-spline weights."""
    x = g + 2.0
    i = dr.clip(dr.floor(x), 3.0, float(n - 1))
    u = x - (i - 3.0) - 3.0
    v = 1.0 - u
    w = (v * v * v / 6.0,
         (u * u * (3.0 * u - 6.0) + 4.0) / 6.0,
         (((-3.0 * u + 3.0) * u + 3.0) * u + 1.0) / 6.0,
         u * u * u / 6.0)
    # 1-based window column i reads the columns i − 2 … i + 1, 0-based i − 3 … i
    return mi.UInt32(i), w


# -----------------------------------------------------------------------------------------------------------------
# The vignetting
# -----------------------------------------------------------------------------------------------------------------

def _bspline_basis(knots, p, x):
    """Every degree-p B-spline basis function on the clamped knot vector `knots` at x (Cox–de Boor; 0/0 := 0, the last
    non-empty span closed on the right, x clamped onto the knots), VisualGeometryToolkitCore's `bspline_basis`."""
    K = len(knots)
    lo, hi = knots[0], knots[-1]
    xc = dr.clip(x, lo, hi)
    last = K - 1                                  # 1-based index of the last non-empty span
    while last > 1 and not (knots[last - 1] < knots[last]):
        last -= 1
    N = []
    for i in range(1, K):
        inside = (knots[i - 1] <= xc) & (xc < knots[i])
        if i == last:
            inside = inside | (xc == hi)
        N.append(dr.select(inside, mi.Float64(1.0), mi.Float64(0.0)))
    for d in range(1, p + 1):
        M = []
        for i in range(1, K - d):
            den1 = knots[i + d - 1] - knots[i - 1]
            den2 = knots[i + d] - knots[i]
            t1 = (xc - knots[i - 1]) / den1 * N[i - 1] if den1 > 0 else mi.Float64(0.0)
            t2 = (knots[i + d] - xc) / den2 * N[i] if den2 > 0 else mi.Float64(0.0)
            M.append(t1 + t2)
        N = M
    return N[:K - p - 1]


def _clamped_knots(n, p, lo, hi):
    """VisualGeometryToolkitCore's `clamped_knots(n, p, lo, hi)`: p + 1 knots at each end, n − p − 1 uniform interior ones."""
    L = n - p + 1
    br = [lo + (hi - lo) * (k / (L - 1)) for k in range(L)] if (lo, hi) != (0.0, 1.0) else [k / (L - 1) for k in range(L)]
    return [br[0]] * p + br + [br[-1]] * p


def _projective_knots(n, p):
    """VisualRadiometryToolkitCore's `projective_knots(n, p)`: the knots k / (m + k), k = 1 … m + p − 1 (m = n − 2p), clamped on [0, 1]."""
    m = n - 2 * p
    if m < 1:
        raise ValueError(f"vrtk_radiometric: a projective radial profile has more than 2p = {2 * p} control points, got {n}")
    return [0.0] * (p + 1) + [k / (k + float(m)) for k in range(1, m + p)] + [1.0] * (p + 1)


class _Gathered:
    """The control points as a differentiable array and their width-1 entries."""

    def entries(self):
        return [dr.gather(mi.Float64, self.P, k) for k in range(self.count)]


class _TensorProductVignetting(_Gathered):
    def __init__(self, b):
        self.p, self.q = int(b["degree"][0]), int(b["degree"][1])
        self.kx = [_float(k) for k in b["knots_x"]]
        self.ky = [_float(k) for k in b["knots_y"]]
        rows = b["control_points"]                    # row i: x index i
        self.nx, self.ny = len(rows), len(rows[0])
        self.count = self.nx * self.ny
        if (len(self.kx) != self.nx + self.p + 1 or len(self.ky) != self.ny + self.q + 1 or any(len(r) != self.ny for r in rows)
                or self.p < 1 or self.q < 1):
            raise ValueError(f"vrtk_radiometric: a tensor-product vignetting of {self.nx} × {self.ny} control points of degree "
                             f"({self.p}, {self.q}) has {self.nx + self.p + 1} and {self.ny + self.q + 1} knots, got "
                             f"{len(self.kx)} and {len(self.ky)}")
        self.P = mi.Float64([_float(rows[i][j]) for j in range(self.ny) for i in range(self.nx)])   # column-major, vec(P)

    def value(self, u):
        Nx = _bspline_basis(self.kx, self.p, u.x)
        My = _bspline_basis(self.ky, self.q, u.y)
        P = self.entries()
        total = None
        for i in range(self.nx):                       # dot(Nx, P * My)
            row = None
            for j in range(self.ny):
                t = P[i + j * self.nx] * My[j]
                row = t if row is None else row + t
            t = Nx[i] * row
            total = t if total is None else total + t
        return total


class _RadialVignetting(_Gathered):
    def __init__(self, b):
        self.p = int(b["degree"])
        self.center = (_float(b["center"][0]), _float(b["center"][1]))
        self.radius = _float(b["radius"])
        self.chart = b["chart"]
        cp = [_float(x) for x in b["control_points"]]
        self.count = len(cp)
        if self.chart == "linear":
            self.knots = _clamped_knots(self.count, self.p, 0.0, 1.0)
        elif self.chart == "projective":
            self.knots = _projective_knots(self.count, self.p)
        else:
            raise ValueError(f"vrtk_radiometric: a radial vignetting's chart is linear or projective, got {self.chart!r}")
        self.P = mi.Float64(cp)

    def value(self, u):
        dx = u.x - self.center[0]
        dy = u.y - self.center[1]
        d = dr.sqrt(dx * dx + dy * dy)
        rho = d / self.radius if self.chart == "linear" else d / (d + self.radius)
        B = _bspline_basis(self.knots, self.p, rho)
        P = self.entries()
        total = None
        for k in range(self.count):
            t = B[k] * P[k]
            total = t if total is None else total + t
        return total


class _LogVignetting:
    def __init__(self, b):
        self.spline = _read_vignetting(b["spline"])

    @property
    def P(self):
        return self.spline.P

    def value(self, u):
        return dr.exp(self.spline.value(u))


def _read_vignetting(b):
    t = b["type"]
    if t in _VIGNETTING_KEYS:
        _known(b, _VIGNETTING_KEYS[t], f"the {t} vignetting")
    if t == "tensor_product":
        return _TensorProductVignetting(b)
    if t == "radial":
        return _RadialVignetting(b)
    if t == "log":
        return _LogVignetting(b)
    raise ValueError(f"vrtk_radiometric: {t!r} is not a vignetting type (tensor_product, radial, log)")


# -----------------------------------------------------------------------------------------------------------------
# The sensor
# -----------------------------------------------------------------------------------------------------------------

class RadiometricSensor(mi.Sensor):
    """Mitsuba's sensor of a `RadiometricCamera` (the plugin `vrtk_radiometric`). Properties: `filename` (the
    `vrtk/radiometric_camera/v1.0` file), `to_world` (the pose, camera -> world, in the camera's x-right, y-down,
    z-forward frame), `scene_units_per_metre` (default 1.0), and the film, whose size is the camera's image size."""

    def __init__(self, props):
        super().__init__(props)
        if not mi.variant().startswith(("llvm_", "cuda_")):
            raise RuntimeError(f"vrtk_radiometric: the sensor evaluates in a JIT variant (llvm_ad_*, cuda_ad_*), not {mi.variant()}")
        self.filename = props.get("filename")
        if self.filename is None:
            raise ValueError("vrtk_radiometric: the property `filename` names the vrtk/radiometric_camera file")
        resolver = mi.file_resolver() if hasattr(mi, "file_resolver") else mi.Thread.thread().file_resolver()
        self.path = str(resolver.resolve(self.filename))    # a relative name: through the scene's search path
        self.scale = float(props.get("scene_units_per_metre", 1.0))
        self.camera = RadiometricCamera.from_file(self.path)
        film = self.film()
        size = film.size()
        if (int(size[0]), int(size[1])) != (self.camera.width, self.camera.height):
            raise ValueError(f"vrtk_radiometric: the film is {int(size[0])} x {int(size[1])}, the camera's image "
                             f"{self.camera.width} x {self.camera.height}")
        # the pixel's estimate is the mean over its footprint (a box filter, no border): any other reconstruction filter
        # mixes neighbouring pixels' flux into it
        if not film.rfilter().is_box_filter() or film.sample_border():
            raise ValueError("vrtk_radiometric: the film's reconstruction filter is the box filter ({\"type\": \"box\"}) "
                             "and it samples no border (sample_border false): a pixel is the mean over its footprint")
        self.m_needs_sample_3 = True        # the aperture sample

    def sensor_position(self, position_sample):
        """The sensor position p (COLMAP pixels, double) of a film sample: the crop's offset and size applied."""
        f = self.film()
        off, cs = f.crop_offset(), f.crop_size()
        return mi.Point2d(float(off[0]) + mi.Float64(position_sample.x) * float(cs[0]),
                          float(off[1]) + mi.Float64(position_sample.y) * float(cs[1]))

    def _world_ray(self, p, a_hat):
        """The world ray (single precision, Mitsuba's) of the sensor positions `p` from the unit disc points `a_hat`:
        origin, unit direction, the vignetting V(p) and whether the camera images p."""
        a, d, V, valid = self.camera.rays(p, a_hat)
        T = self.m_to_world
        return T @ mi.Point3f(mi.Point3d(a) * self.scale), dr.normalize(T @ mi.Vector3f(d)), V, valid

    def sample_ray(self, time, sample1, sample2, sample3, active=True):
        # Mitsuba's names (its Python integrators give them by keyword): sample1 the wavelength sample, sample2 the film
        # position sample, sample3 the aperture sample
        wavelengths, wav_weight = self.sample_wavelengths(dr.zeros(mi.SurfaceInteraction3f), sample1, active)
        p = self.sensor_position(sample2)
        a_hat = mi.Point2d(mi.warp.square_to_uniform_disk_concentric(sample3))
        o, d, V, valid = self._world_ray(p, a_hat)
        weight = wav_weight * mi.Float(dr.select(valid & active, V, 0.0))
        return mi.Ray3f(o, d, time, wavelengths), weight

    def sample_ray_differential(self, time, sample1, sample2, sample3, active=True):
        """The ray of `sample_ray` and its differentials: the rays of the sensor positions one pixel to the right and one
        pixel down (p + (1, 0) and p + (0, 1), COLMAP pixels: a pixel's footprint, crop or none) from the same aperture
        point. Where the camera does not image a neighbour (an absent spline node), that differential is the ray itself."""
        wavelengths, wav_weight = self.sample_wavelengths(dr.zeros(mi.SurfaceInteraction3f), sample1, active)
        p = self.sensor_position(sample2)
        a_hat = mi.Point2d(mi.warp.square_to_uniform_disk_concentric(sample3))
        o, d, V, valid = self._world_ray(p, a_hat)
        ox, dx, _, vx = self._world_ray(mi.Point2d(p.x + 1.0, p.y), a_hat)
        oy, dy, _, vy = self._world_ray(mi.Point2d(p.x, p.y + 1.0), a_hat)
        ray = mi.RayDifferential3f(mi.Ray3f(o, d, time, wavelengths))
        ray.o_x, ray.d_x = dr.select(vx, ox, o), dr.select(vx, dx, d)
        ray.o_y, ray.d_y = dr.select(vy, oy, o), dr.select(vy, dy, d)
        ray.has_differentials = True
        weight = wav_weight * mi.Float(dr.select(valid & active, V, 0.0))
        return ray, weight

    def bbox(self):
        return mi.ScalarBoundingBox3f()

    def traverse(self, callback):
        # the camera's arrays themselves: `params[key] = value; params.update()` assigns into them in place, so the
        # next ray reads the new value (the selftest's "traverse" check)
        super().traverse(callback)
        for key, value in self.camera.parameters().items():
            callback.put(key, value, mi.ParamFlags.Differentiable)

    def to_string(self):
        return f"RadiometricSensor[filename={self.filename!r}, image={self.camera.width} x {self.camera.height}]"


def register():
    """Register the sensor `vrtk_radiometric` with Mitsuba (after `mi.set_variant`)."""
    mi.register_sensor(PLUGIN_NAME, lambda props: RadiometricSensor(props))
