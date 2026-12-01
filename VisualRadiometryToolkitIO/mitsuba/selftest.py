"""The sensor's own checks, run by VisualRadiometryToolkitIO's test "mitsuba sensor: its refusals, parameter updates,
gradients and an integrator's render" on the cameras it writes into DIR:

    python selftest.py DIR [VARIANT]

- refusals: a film whose reconstruction filter is not the box filter, a film that samples a border, and hand-edited
  records (an unknown key at the top and inside the focus surface, a later major version, a later minor version with
  a key the sensor does not read, another matrix layout or pixel frame, a tensor-product field whose knot count does not
  fit its control points, a focus system of the wrong shape, too few nodal values, a lens record the sensor does not
  evaluate); a later minor version without new keys is read;
- a relative file name, resolved through Mitsuba's file resolver;
- `mi.traverse(scene)` + `params.update()`: a changed focus surface changes the rays, to those of the record that holds
  the changed values;
- gradients through `sample_ray` (the camera's evaluation) in every parameter group against central finite
  differences of the double-precision evaluation;
- an integrator's render honours the aperture sample: a wide aperture blurs an out-of-focus checkerboard, a 1 μm one
  does not;
- gradients through a render: with the `path` integrator, of the spline lens's controls and the vignetting's control
  points (against finite differences of the render at the same seed); with `prb` and `prbvolpath`, of a scene
  parameter (the plane's reflectance) with the exported camera fixed.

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


def cam_file(name):
    return os.path.join(DIR, name + ".json")


def film(w, h, **kw):
    return dict({"type": "hdrfilm", "width": w, "height": h, "rfilter": {"type": "box"}, "pixel_format": "rgb"}, **kw)


def sensor(path, **film_kw):
    c = vrtk_sensor.RadiometricCamera.from_file(path)
    return mi.load_dict({"type": vrtk_sensor.PLUGIN_NAME, "filename": path, "film": film(c.width, c.height, **film_kw)})


def refused(what, make):
    try:
        make()
    except Exception as ex:      # noqa: BLE001  (Mitsuba wraps a plugin's error in its own)
        check("refuses " + what, True, str(ex).splitlines()[-1][:110])
        return
    check("refuses " + what, False, "accepted")


# --- refusals ----------------------------------------------------------------------------------------------------
base = cam_file("spline_log_projective")
refused("a gaussian reconstruction filter", lambda: sensor(base, rfilter={"type": "gaussian"}))
refused("a film that samples a border", lambda: sensor(base, sample_border=True))
with open(base) as f:
    record = json.load(f)


def edited(name, edit):
    r = copy.deepcopy(record)
    edit(r)
    path = os.path.join(DIR, "edited_" + name + ".json")
    with open(path, "w") as f:
        json.dump(r, f)
    return path


refused("an unknown top-level key", lambda: vrtk_sensor.RadiometricCamera.from_file(edited("top", lambda r: r.update(extra=1))))
refused("an unknown focus key", lambda: vrtk_sensor.RadiometricCamera.from_file(edited("focuskey", lambda r: r["focus"].update(weights=[]))))
refused("a later major version", lambda: vrtk_sensor.RadiometricCamera.from_file(edited("major", lambda r: r.update(schema="vrtk/radiometric_camera/v2.0"))))
refused("a later minor version with a new key", lambda: vrtk_sensor.RadiometricCamera.from_file(
    edited("minorkey", lambda r: (r.update(schema="vrtk/radiometric_camera/v1.1"), r["aperture"].update(shape="hexagon")))))
refused("another matrix layout", lambda: vrtk_sensor.RadiometricCamera.from_file(edited("layout", lambda r: r["conventions"].update(matrix_layout="columns"))))
refused("another pixel frame", lambda: vrtk_sensor.RadiometricCamera.from_file(edited("frame", lambda r: r["units"].update(pixel="opencv"))))
refused("a focus system of the wrong shape", lambda: vrtk_sensor.RadiometricCamera.from_file(edited("system", lambda r: r["focus"]["system"].pop())))
refused("too few nodal values", lambda: vrtk_sensor.RadiometricCamera.from_file(edited("params", lambda r: r["focus"]["parameters"].pop())))
refused("a lens it does not evaluate", lambda: vrtk_sensor.RadiometricCamera.from_file(edited("lens", lambda r: r["camera"].update(lens={"equidistant": []}))))
with open(cam_file("pinhole_tensor_product")) as f:
    tp_record = json.load(f)
tp_bad = copy.deepcopy(tp_record)
tp_bad["vignetting"]["knots_x"].pop()
with open(os.path.join(DIR, "edited_knots.json"), "w") as f:
    json.dump(tp_bad, f)
refused("a tensor-product field whose knots do not fit its control points",
        lambda: vrtk_sensor.RadiometricCamera.from_file(os.path.join(DIR, "edited_knots.json")))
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
def plane_scene(camera_path, integrator, reflectance, distance=0.7):
    cc = vrtk_sensor.RadiometricCamera.from_file(camera_path)
    return mi.load_dict({
        "type": "scene", "integrator": {"type": integrator, "max_depth": 2},
        "sensor": {"type": vrtk_sensor.PLUGIN_NAME, "filename": camera_path, "film": film(cc.width, cc.height)},
        "plane": {"type": "rectangle",
                  "to_world": mi.ScalarTransform4f().translate([0, 0, distance]).rotate([1, 0, 0], 180).scale([2, 2, 1]),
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
ramp = np.fromfunction(lambda i, j, c: 0.2 + 0.6 * (0.5 + 0.5 * np.sin(j / 7.0) * np.cos(i / 9.0)), (64, 64, 3)).astype(np.float32)
smooth = {"type": "bitmap", "bitmap": mi.Bitmap(ramp), "raw": True}
AG = dr.ADFlag.Default | dr.ADFlag.AllowNoGrad


def render_gradient(scene, params, key, spp=8, rel=1e-3):
    val = params[key]
    dr.enable_grad(val); params.update()
    dr.backward(dr.mean(mi.render(scene, params, spp=spp, seed=7)), flags=AG)
    g = np.array(dr.grad(val)).ravel(); dr.disable_grad(val)
    i = int(np.argmax(np.abs(g)))
    x = np.array(val).ravel().astype(np.float64)
    h = rel * max(abs(x[i]), 1e-6)
    e = np.zeros_like(x); e[i] = h
    T = type(val)
    params[key] = T(x + e); params.update(); fp = float(np.array(dr.mean(mi.render(scene, params, spp=spp, seed=7))).ravel()[0])
    params[key] = T(x - e); params.update(); fm = float(np.array(dr.mean(mi.render(scene, params, spp=spp, seed=7))).ravel()[0])
    params[key] = T(x); params.update()
    return g[i], (fp - fm) / (2 * h)


scene = plane_scene(cam_file("spline_radial"), "path", smooth, distance=2.0)
params = mi.traverse(scene)
for key in ("sensor.lens.controls_x", "sensor.lens.controls_y", "sensor.vignetting.control_points"):
    g, fd = render_gradient(scene, params, key)
    check(f"d/d {key} through a path render", abs(g - fd) <= 0.05 * abs(fd) and abs(fd) > 0, f"AD {g:.4e}, FD {fd:.4e}")
for key in ("sensor.aperture_radius", "sensor.focus.parameters"):
    g, fd = render_gradient(scene, params, key, rel=0.05)
    print(f"INFO d/d {key} through a path render (not asserted): AD {g:.4e}, FD {fd:.4e}")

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
