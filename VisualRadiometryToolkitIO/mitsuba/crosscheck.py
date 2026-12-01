"""The sensor's rays at given samples, for the cross-check against VisualRadiometryToolkitCore.

    python crosscheck.py CAMERA.json SAMPLES.json OUT.json [VARIANT]

SAMPLES.json: {"position": [[u, v], …], "aperture": [[s, t], …]} (pairs, film and aperture samples in [0, 1)²,
single-precision values), "to_world": the 4 × 4 pose (rows), "scene_units_per_metre": s, "crop": [x, y, w, h] or
null (the film's crop window)}. OUT.json holds, per pair,
the sensor position p and the unit disc point â the sensor evaluated (double), the camera-frame ray of
`RadiometricCamera.rays` (double: the aperture point in metres, the direction, the vignetting, valid) and the world
ray and weight of the Mitsuba sensor's `sample_ray` (single precision, the weight's first channel). VARIANT defaults to
llvm_ad_rgb.
"""

import json
import os
import sys

import drjit as dr
import mitsuba as mi
import numpy as np


def main(camera_path, samples_path, out_path, variant="llvm_ad_rgb"):
    mi.set_variant(variant)
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import vrtk_sensor
    vrtk_sensor.register()
    with open(samples_path) as f:
        s = json.load(f)
    cam = vrtk_sensor.RadiometricCamera.from_file(camera_path)
    film = {"type": "hdrfilm", "width": cam.width, "height": cam.height, "rfilter": {"type": "box"}}
    if s.get("crop"):
        x, y, w, h = s["crop"]
        film.update(crop_offset_x=x, crop_offset_y=y, crop_width=w, crop_height=h)
    sensor = mi.load_dict({
        "type": vrtk_sensor.PLUGIN_NAME, "filename": camera_path,
        "to_world": mi.ScalarTransform4f(s["to_world"]),
        "scene_units_per_metre": float(s["scene_units_per_metre"]),
        "film": film,
    })
    pos = mi.Point2f([q[0] for q in s["position"]], [q[1] for q in s["position"]])
    ap = mi.Point2f([q[0] for q in s["aperture"]], [q[1] for q in s["aperture"]])
    n = dr.width(pos)
    p = sensor.sensor_position(pos)
    a_hat = mi.Point2d(mi.warp.square_to_uniform_disk_concentric(ap))
    a, d, V, valid = sensor.camera.rays(p, a_hat)
    ray, weight = sensor.sample_ray(dr.zeros(mi.Float, n), dr.full(mi.Float, 0.5, n), pos, ap)
    def flat(x):        # an array's n entries as Python numbers (a width-1 array, a literal, broadcast)
        return [x.item() for x in np.broadcast_to(np.asarray(x), (n,))]

    def cols(v):
        return [flat(v[k]) for k in range(len(v))]

    out = {
        "variant": variant, "mitsuba": mi.__version__, "drjit": dr.__version__,
        "p": cols(p), "a_hat": cols(a_hat),
        "camera_origin": cols(a), "camera_direction": cols(d), "vignetting": flat(V),
        "valid": flat(valid),
        "world_origin": cols(ray.o), "world_direction": cols(ray.d), "world_weight": flat(weight[0]),
    }
    with open(out_path, "w") as f:
        json.dump(out, f)


if __name__ == "__main__":
    main(*sys.argv[1:])
