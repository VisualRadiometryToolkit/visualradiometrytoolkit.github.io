"""The sensor's own checks, run by VisualRadiometryToolkitIO's test "mitsuba sensor: its refusals, parameter updates,
gradients and an integrator's render" on the cameras it writes into DIR:

    python selftest.py DIR [VARIANT]

- refusals, each matched by its message: a film whose reconstruction filter is not the box filter, a film that samples a
  border, and hand-edited records (an unknown key at the top and inside the focus surface, a later major version, a later
  minor version with a key the sensor does not read, another matrix layout or pixel frame, a tensor-product field whose
  knot count does not fit its control points, a focus system of the wrong shape, too few nodal values, a focus system
  whose largest entry of a weight's row or of an affine row is off by 1e-6 of itself, a lens record the sensor does not
  evaluate); a later minor version without new keys is read;
- a relative file name, resolved through Mitsuba's file resolver;
- `mi.traverse(scene)` + `params.update()`: a changed focus surface changes the rays, to those of the record that holds
  the changed values;
- ray differentials: the rays one pixel to the right and one pixel down, with a film crop and without;
- gradients through `sample_ray` (the camera's evaluation) in every parameter group against central finite
  differences of the double-precision evaluation;
- an integrator's render honours the aperture sample: a wide aperture blurs an out-of-focus checkerboard, a 1 μm one
  does not;
- gradients through a render, against central finite differences at the gradient phase's samples: with the `path` and
  `direct_projective` integrators, in every parameter group (the aperture radius and the focus surface's nodal values on a
  50 mm aperture; the spline lens's three control components and the vignetting's control points); the radiative
  backpropagation integrators' behaviour with a camera parameter's gradient enabled, pinned (`prb` and `prb_basic`
  raise; `prbvolpath` gives 0 for the lens, the aperture and the focus surface and twice the vignetting's); with `prb`
  and `prbvolpath`, a scene parameter (the plane's reflectance) with the exported camera fixed.

Prints each check and "selftest: every check holds"; exits 1 on any failure.
"""

import copy
import json
import os
import sys

import drjit as dr
import mitsuba as mi
import numpy as np

DIR = sys.argv[1]
mi.set_variant(sys.argv[2] if len(sys.argv) > 2 else "llvm_ad_rgb")
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import vrtk_sensor  # noqa: E402

vrtk_sensor.register()
FAILED = []


def check(name, ok, detail=""):
    print(("ok   " if ok else "FAIL ") + name + (f"  ({detail})" if detail else ""))
    if not ok:
        FAILED.append(name)


def _chain(ex):
    """An exception and the ones it was raised from."""
    while ex is not None:
        yield ex
        ex = ex.__cause__ or ex.__context__


def cam_file(name):
    return os.path.join(DIR, name + ".json")


def film(w, h, **kw):
    return dict({"type": "hdrfilm", "width": w, "height": h, "rfilter": {"type": "box"}, "pixel_format": "rgb"}, **kw)


def sensor(path, **film_kw):
    c = vrtk_sensor.RadiometricCamera.from_file(path)
    return mi.load_dict({"type": vrtk_sensor.PLUGIN_NAME, "filename": path, "film": film(c.width, c.height, **film_kw)})


def refused(what, expected, make):
    """`make()` raises the sensor's own refusal: an error whose message holds "vrtk_radiometric:" and `expected` (Mitsuba
    wraps a plugin's error in its own, so the message is searched, not matched whole)."""
    try:
        make()
    except Exception as ex:      # noqa: BLE001
        msg = str(ex)
        line = next((ln for ln in msg.splitlines() if "vrtk_radiometric:" in ln), msg.splitlines()[-1])
        check("refuses " + what, "vrtk_radiometric:" in msg and expected in msg, line.strip()[:110])
        return
    check("refuses " + what, False, "accepted")


def from_file(path):
    return lambda: vrtk_sensor.RadiometricCamera.from_file(path)


# --- refusals ----------------------------------------------------------------------------------------------------
base = cam_file("spline_log_projective")
BOX = "the film's reconstruction filter is the box filter"
refused("a gaussian reconstruction filter", BOX, lambda: sensor(base, rfilter={"type": "gaussian"}))
refused("a film that samples a border", BOX, lambda: sensor(base, sample_border=True))
with open(base) as f:
    record = json.load(f)


def edited(name, edit, source=None):
    r = copy.deepcopy(record if source is None else source)
    edit(r)
    path = os.path.join(DIR, "edited_" + name + ".json")
    with open(path, "w") as f:
        json.dump(r, f)
    return path


def bump_largest(row):
    k = max(range(len(row)), key=lambda j: abs(row[j]))
    row[k] *= 1 + 1e-6


refused("an unknown top-level key", "the record holds the key(s) extra", from_file(edited("top", lambda r: r.update(extra=1))))
refused("an unknown focus key", "the focus surface holds the key(s) weights", from_file(edited("focuskey", lambda r: r["focus"].update(weights=[]))))
refused("a later major version", "is not a vrtk/radiometric_camera/v1 file",
        from_file(edited("major", lambda r: r.update(schema="vrtk/radiometric_camera/v2.0"))))
refused("a later minor version with a new key", "the aperture holds the key(s) shape",
        from_file(edited("minorkey", lambda r: (r.update(schema="vrtk/radiometric_camera/v1.1"), r["aperture"].update(shape="hexagon")))))
refused("another matrix layout", "matrices by rows; the file states",
        from_file(edited("layout", lambda r: r["conventions"].update(matrix_layout="columns"))))
refused("another pixel frame", "states the pixel frame 'opencv'", from_file(edited("frame", lambda r: r["units"].update(pixel="opencv"))))
refused("a focus system of the wrong shape", "an (N + 3) × N system", from_file(edited("system", lambda r: r["focus"]["system"].pop())))
refused("too few nodal values", "as many parameters (8 given)", from_file(edited("params", lambda r: r["focus"]["parameters"].pop())))
refused("a focus system that is not its nodes' (a weight's row edited)", "the focus surface's `system` is not the spline system of its nodes",
        from_file(edited("systemw", lambda r: bump_largest(r["focus"]["system"][1]))))
refused("a focus system that is not its nodes' (an affine row edited)", "the focus surface's `system` is not the spline system of its nodes",
        from_file(edited("systema", lambda r: bump_largest(r["focus"]["system"][-2]))))
refused("a lens it does not evaluate", 'the lens record {"equidistant": []} is not one the sensor evaluates',
        from_file(edited("lens", lambda r: r["camera"].update(lens={"equidistant": []}))))
with open(cam_file("pinhole_tensor_product")) as f:
    tp_record = json.load(f)
refused("a tensor-product field whose knots do not fit its control points", "a tensor-product vignetting of 5 × 4 control points",
        from_file(edited("knots", lambda r: r["vignetting"]["knots_x"].pop(), source=tp_record)))
try:
    vrtk_sensor.RadiometricCamera.from_file(edited("minor", lambda r: r.update(schema="vrtk/radiometric_camera/v1.3")))
    check("reads a later minor version without new keys", True)
except Exception as ex:  # noqa: BLE001
    check("reads a later minor version without new keys", False, str(ex))

# --- a relative file name ----------------------------------------------------------------------------------------
resolver = mi.file_resolver() if hasattr(mi, "file_resolver") else mi.Thread.thread().file_resolver()
resolver.prepend(DIR)
try:
    s = mi.load_dict({"type": vrtk_sensor.PLUGIN_NAME, "filename": "pinhole_none.json", "film": film(64, 48)})   # the test cameras' size
    check("resolves a relative file name through the file resolver", os.path.isabs(s.path), s.path)
except Exception as ex:  # noqa: BLE001
    check("resolves a relative file name through the file resolver", False, str(ex))

# --- mi.traverse + params.update() reach the rays --------------------------------------------------------------------
c = vrtk_sensor.RadiometricCamera.from_file(base)
scene = mi.load_dict({"type": "scene", "sensor": {"type": vrtk_sensor.PLUGIN_NAME, "filename": base, "film": film(c.width, c.height)}})
params = mi.traverse(scene)
s = scene.sensors()[0]
ps = mi.Point2f(np.linspace(0.1, 0.9, 50), np.linspace(0.85, 0.15, 50))
ap = mi.Point2f(np.linspace(0.05, 0.95, 50), np.linspace(0.3, 0.7, 50))


def rays(sens):
    ray, w = sens.sample_ray(dr.zeros(mi.Float, 50), dr.full(mi.Float, 0.5, 50), ps, ap)
    return np.array(ray.d), np.array(w)


d0, _ = rays(s)
scaled = [1.3 * float(x) for x in record["focus"]["parameters"]]
params["sensor.focus.parameters"] = mi.Float64(scaled)
params.update()
d1, _ = rays(s)
ref, _ = rays(sensor(edited("scaledfocus", lambda r: r["focus"].update(parameters=scaled))))
check("params.update() changes the rays", float(np.abs(d1 - d0).max()) > 1e-6, f"max change {float(np.abs(d1 - d0).max()):.2e}")
check("params.update() gives the changed record's rays", float(np.abs(d1 - ref).max()) == 0.0, f"max diff {float(np.abs(d1 - ref).max()):.2e}")

# --- ray differentials: the rays one pixel to the right and one pixel down, with a film crop or without ---------------------
pin = cam_file("pinhole_none")
# K as the sensor read it (its K⁻¹; a pinhole without skew): the selftest never parses a camera body itself
(ix, sk, ox), (_, iy, oy) = vrtk_sensor.RadiometricCamera.from_file(pin).Kinv
assert sk == 0.0, "the pinhole fixture has no skew"
fx, fy = 1.0 / ix, 1.0 / iy
cx, cy = -ox * fx, -oy * fy


def pixel(d):
    """The pixel a camera-frame direction images through the pinhole (to_world is the identity)."""
    d = np.array(d, dtype=np.float64)
    return fx * d[0] / d[2] + cx, fy * d[1] / d[2] + cy


n = 30
for crop in (None, (10, 7, 20, 16)):
    kw = {} if crop is None else dict(crop_offset_x=crop[0], crop_offset_y=crop[1], crop_width=crop[2], crop_height=crop[3])
    s = sensor(pin, **kw)
    ps = mi.Point2f(np.linspace(0.05, 0.95, n), np.linspace(0.9, 0.1, n))
    ray, _ = s.sample_ray_differential(dr.zeros(mi.Float, n), dr.full(mi.Float, 0.5, n), ps, dr.full(mi.Point2f, 0.5, n))
    u, v = pixel(ray.d)                                   # the aperture's centre (sample (0.5, 0.5)): the pinhole's rays
    ux, vx = pixel(ray.d_x)
    uy, vy = pixel(ray.d_y)
    deviation = max(np.abs(ux - u - 1).max(), np.abs(vx - v).max(), np.abs(uy - u).max(), np.abs(vy - v - 1).max())
    where = "no crop" if crop is None else f"a {crop[2]} × {crop[3]} crop of the {int(s.film().size()[0])} × {int(s.film().size()[1])} film"
    check(f"ray differentials step one pixel ({where})", bool(ray.has_differentials) and deviation < 1e-3, f"largest deviation {deviation:.1e} px")

# --- gradients through the evaluation (sample positions and aperture points fixed) ------------------------------------
for name in ("spline_log_projective", "pinhole_tensor_product"):
    cam = vrtk_sensor.RadiometricCamera.from_file(cam_file(name))
    p = mi.Point2d(np.linspace(3.0, cam.width - 3.0, 40), np.linspace(cam.height - 4.0, 4.0, 40))
    ah = mi.Point2d(np.linspace(-0.6, 0.5, 40), np.linspace(0.4, -0.7, 40))

    def objective():
        a, d, V, valid = cam.rays(p, ah)
        return dr.sum(dr.select(valid, d.x + 2 * d.y + 3 * a.x + V, 0.0))

    for key, val in cam.parameters().items():
        dr.enable_grad(val)
        f = objective()
        dr.backward(f)
        g = np.array(dr.grad(val)).ravel()
        dr.disable_grad(val)
        i = int(np.argmax(np.abs(g)))
        x = np.array(val).ravel()
        h = 1e-6 * max(abs(x[i]), 1e-3)
        dr.scatter(val, float(x[i] + h), i); fp = float(np.array(objective()).ravel()[0])
        dr.scatter(val, float(x[i] - h), i); fm = float(np.array(objective()).ravel()[0])
        dr.scatter(val, float(x[i]), i)
        fd = (fp - fm) / (2 * h)
        check(f"d/d {key} through sample's evaluation ({name})", abs(g[i] - fd) <= 1e-5 * max(abs(fd), 1e-8) + 1e-9,
              f"AD {g[i]:.6e}, FD {fd:.6e}")

# --- an integrator's render honours the aperture sample (defocus) -------------------------------------------------------
def plane_scene(camera_path, integrator, reflectance, distance=0.7, size=2):
    cc = vrtk_sensor.RadiometricCamera.from_file(camera_path)
    return mi.load_dict({
        "type": "scene", "integrator": {"type": integrator, "max_depth": 2},
        "sensor": {"type": vrtk_sensor.PLUGIN_NAME, "filename": camera_path, "film": film(cc.width, cc.height)},
        "plane": {"type": "rectangle",
                  "to_world": mi.ScalarTransform4f().translate([0, 0, distance]).rotate([1, 0, 0], 180).scale([size, size, 1]),
                  "bsdf": {"type": "diffuse", "reflectance": reflectance}},
        "light": {"type": "constant"}})


checker = {"type": "checkerboard", "color0": 0.0, "color1": 1.0, "to_uv": mi.ScalarTransform4f().scale([20, 20, 1])}
mid = {}
for name in ("defocus_wide", "defocus_pinhole"):
    img = np.array(mi.render(plane_scene(cam_file(name), "path", checker), spp=64, seed=3))[:, :, 0]
    mid[name] = float(((img > 0.15) & (img < 0.85)).mean())
check("a wide aperture blurs an out-of-focus plane (the aperture sample is drawn)",
      mid["defocus_wide"] > 0.5 and mid["defocus_wide"] > 3 * mid["defocus_pinhole"],
      f"mid-grey pixels: wide {mid['defocus_wide']:.2f}, 1 μm {mid['defocus_pinhole']:.2f}")

# --- gradients through a render ----------------------------------------------------------------------------------------
# A plane filling the view (no visibility edge) with a smooth texture of a few pixels' period, and a linear objective (the
# render weighted by a fixed random image): its gradient does not depend on the primal render, so the gradient phase's own
# samples (seed_grad) are the finite differences' too, and the two agree to the finite differences' precision.
tex = np.fromfunction(lambda i, j, c: 0.2 + 0.6 * (0.5 + 0.5 * np.sin(j / 1.1) * np.cos(i / 1.3)), (64, 64, 3)).astype(np.float32)
# (`accel` off: CUDA's texture units interpolate with fixed-point weights, steps a finite difference would read)
textured = {"type": "bitmap", "bitmap": mi.Bitmap(tex), "raw": True, "accel": False, "to_uv": mi.ScalarTransform4f().scale([10, 10, 1])}
AG = dr.ADFlag.Default | dr.ADFlag.AllowNoGrad
WEIGHTS = {}


def weights(shape):
    if shape not in WEIGHTS:
        WEIGHTS[shape] = np.random.RandomState(0).uniform(0.0, 1.0, shape).astype(np.float32)
    return WEIGHTS[shape]


def objective(img):
    """The objective of the gradient phase (single precision, Dr.Jit)."""
    return dr.mean(img * mi.TensorXf(weights(tuple(dr.shape(img)))), axis=None)


def objective64(img):
    """The same objective summed in double precision: a finite difference reads changes of about 1e-6 of it, below
    single precision's rounding of the sum."""
    a = np.array(img, dtype=np.float64)
    return float((a * weights(a.shape)).mean())


def big_plane_scene(camera_path, integrator):
    return plane_scene(camera_path, integrator, textured, distance=2.0, size=20)


def render_ad(scene, params, key, spp=16):
    """The gradient of the objective in `params[key]` (an array), or the exception the render raises."""
    val = params[key]
    dr.enable_grad(val); params.update()
    try:
        dr.backward(objective(mi.render(scene, params, spp=spp, seed=7, seed_grad=8)), flags=AG)
        return np.array(dr.grad(val)).ravel(), None
    except Exception as ex:  # noqa: BLE001
        return None, ex
    finally:
        dr.disable_grad(val); params.update()


def render_fd(scene, params, key, i, rel, spp=16):
    """The central finite difference of the objective in entry i of `params[key]`, at the gradient phase's samples."""
    val = params[key]
    x = np.array(val).ravel().astype(np.float64)
    h = rel * max(abs(x[i]), 1e-6)
    e = np.zeros_like(x); e[i] = h
    T = type(val)
    params[key] = T(x + e); params.update(); fp = objective64(mi.render(scene, params, spp=spp, seed=8))
    params[key] = T(x - e); params.update(); fm = objective64(mi.render(scene, params, spp=spp, seed=8))
    params[key] = T(x); params.update()
    return (fp - fm) / (2 * h)


# the defocus parameters on a 50 mm aperture (spline_radial's, widened: a blur of about a pixel and a half on the plane)
wide = edited("wide_aperture", lambda r: r["aperture"].update(radius=50.0), source=json.load(open(cam_file("spline_radial"))))
CASES = [(wide, "sensor.aperture_radius", 1e-2), (wide, "sensor.focus.parameters", 1e-2)] + \
        [(cam_file("spline_radial"), "sensor." + k, 1e-3) for k in ("lens.controls_x", "lens.controls_y", "lens.controls_z", "vignetting.control_points")]
FD = {}
for integrator in ("path", "direct_projective"):
    for camera_path, key, rel in CASES:
        scene = big_plane_scene(camera_path, integrator)
        params = mi.traverse(scene)
        g, ex = render_ad(scene, params, key)
        if g is None:
            check(f"d/d {key} through a {integrator} render", False, f"{type(ex).__name__}: {str(ex).splitlines()[0][:90]}")
            continue
        i = int(np.argmax(np.abs(np.nan_to_num(g))))
        fd = render_fd(scene, params, key, i, rel)
        FD[key] = (i, fd)
        check(f"d/d {key} through a {integrator} render", abs(g[i] - fd) <= 0.05 * abs(fd) and fd != 0, f"AD {g[i]:.4e}, FD {fd:.4e}")

# the radiative backpropagation integrators do not differentiate the camera (pinned, so a Mitsuba that changes it is seen):
# prb and prb_basic raise (the camera's gradient never reaches their differential phase); prbvolpath drops the
# lens's, aperture's and focus surface's gradients and doubles the vignetting's
for integrator, says in (("prb", "is not attached to the AD graph"), ("prb_basic", "does not depend on the input variable")):
    raised = []
    for camera_path, key, _ in CASES:
        scene = big_plane_scene(camera_path, integrator)
        g, ex = render_ad(scene, mi.traverse(scene), key)
        raised.append(g is None and says in "".join(str(e) for e in _chain(ex)))
    check(f"{integrator} refuses a camera parameter's gradient (\"{says}\")", all(raised), f"{sum(raised)} of {len(raised)}")
for camera_path, key, rel in CASES:
    scene = big_plane_scene(camera_path, "prbvolpath")
    params = mi.traverse(scene)
    g, ex = render_ad(scene, params, key)
    if g is None:
        check(f"prbvolpath's d/d {key}", False, f"{type(ex).__name__}")
    elif key.endswith("vignetting.control_points"):
        i = FD[key][0]
        fd = render_fd(scene, params, key, i, rel)
        check(f"prbvolpath doubles d/d {key}", abs(g[i] / fd - 2) <= 0.05, f"AD {g[i]:.4e}, FD {fd:.4e}")
    else:
        check(f"prbvolpath drops d/d {key}", float(np.abs(np.nan_to_num(g)).max()) == 0.0 and FD[key][1] != 0,
              f"AD 0 where the path render's FD is {FD[key][1]:.4e}")

# a scene parameter with the exported camera fixed: every integrator, the radiative backpropagation ones included
for integrator in ("prb", "prbvolpath"):
    scene = plane_scene(cam_file("spline_radial"), integrator, {"type": "rgb", "value": [0.5, 0.5, 0.5]}, distance=2.0)
    params = mi.traverse(scene)
    key = "plane.bsdf.reflectance.value"
    val = params[key]
    dr.enable_grad(val); params.update()
    dr.backward(dr.mean(mi.render(scene, params, spp=8, seed=7)))
    g = float(np.array(dr.grad(val)).sum())
    dr.disable_grad(val)
    h = 1e-2
    params[key] = mi.Color3f(0.5 + h); params.update(); fp = float(np.array(dr.mean(mi.render(scene, params, spp=8, seed=7))).ravel()[0])
    params[key] = mi.Color3f(0.5 - h); params.update(); fm = float(np.array(dr.mean(mi.render(scene, params, spp=8, seed=7))).ravel()[0])
    params[key] = mi.Color3f(0.5); params.update()
    fd = (fp - fm) / (2 * h)
    check(f"d/d reflectance with the exported camera fixed ({integrator})", abs(g - fd) <= 0.02 * abs(fd), f"AD {g:.4e}, FD {fd:.4e}")

print("selftest: every check holds" if not FAILED else f"selftest: {len(FAILED)} check(s) failed: {FAILED}")
sys.exit(1 if FAILED else 0)
