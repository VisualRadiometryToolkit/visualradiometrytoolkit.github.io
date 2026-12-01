"""Render a textured plane through an exported radiometric camera with Mitsuba 3.

    python render_plane.py CAMERA.json OUT_PREFIX [--variant llvm_ad_rgb] [--spp 64] [--batch-spp 4]
                           [--texture TEXTURE.npy] [--plane PLANE.json] [--crop X Y W H]

The scene: the camera (the sensor `vrtk_radiometric` of `vrtk_sensor.py`) at the world's origin (`to_world` the
identity: the world frame is the camera frame, x right, y down, z forward, metres), a Lambertian plane textured with
an albedo image, and a constant environment light of radiance 1 (so a point of the plane leaves radiance equal to its
albedo). The plane is the page of PLANE.json, `{"origin": [x, y, z], "u": [x, y, z], "v": [x, y, z]}`: the world
point of the image's top-left corner and the edges along the image's columns and rows (metres); without it, a page
2 m in front of the camera, 2.4 m × 1.8 m, turned 20° about the y axis. The texture is TEXTURE.npy (an H × W × 3
linear albedo array, row 1 at the top) or, without it, a checkerboard of 12 × 9 squares of albedo 0.2 and 0.8.
The image is sampled as the camera's image formation integrates it: uniform over each pixel (a box filter) and over
the aperture disc.

Writes OUT_PREFIX.exr (linear RGB, the camera's image size) and OUT_PREFIX.png (a preview, sRGB) and
OUT_PREFIX_scene.json (the plane and the texture's size, for a comparison render).
"""

import argparse
import json
import math
import os
import sys

import drjit as dr
import mitsuba as mi
import numpy as np


def checkerboard(nx=12, ny=9, texels=16, lo=0.2, hi=0.8):
    """A checkerboard albedo of nx × ny squares, `texels` texels each (H × W × 3, linear)."""
    j = np.arange(nx * texels) // texels
    i = np.arange(ny * texels) // texels
    a = np.where((i[:, None] + j[None, :]) % 2 == 0, hi, lo)
    a[:texels, :texels] = 0.5          # the top-left square marked, so the page's orientation is visible
    return np.repeat(a[:, :, None], 3, axis=2).astype(np.float32)


def default_plane(distance=2.0, width=2.4, height=1.8, yaw_deg=20.0):
    """A page `distance` in front of the camera, `width` × `height`, turned `yaw_deg` about the camera's y axis."""
    c, s = math.cos(math.radians(yaw_deg)), math.sin(math.radians(yaw_deg))
    u = np.array([c, 0.0, -s]) * width        # along the image's columns (x right)
    v = np.array([0.0, 1.0, 0.0]) * height    # along its rows (y down)
    centre = np.array([0.0, 0.0, distance])
    return {"origin": list(centre - u / 2 - v / 2), "u": list(u), "v": list(v)}


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("camera")
    ap.add_argument("out")
    ap.add_argument("--variant", default="llvm_ad_rgb")
    ap.add_argument("--spp", type=int, default=64)
    ap.add_argument("--batch-spp", type=int, default=4, help="samples per pixel of one render call (the batches are averaged)")
    ap.add_argument("--texture", default=None)
    ap.add_argument("--plane", default=None)
    ap.add_argument("--crop", type=int, nargs=4, metavar=("X", "Y", "W", "H"), default=None,
                    help="render only the film's window of W × H pixels at the 0-based pixel (X, Y)")
    a = ap.parse_args()

    mi.set_variant(a.variant)
    sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
    import vrtk_sensor
    vrtk_sensor.register()

    cam = vrtk_sensor.RadiometricCamera.from_file(a.camera)
    texture = np.load(a.texture).astype(np.float32) if a.texture else checkerboard()
    if a.plane:
        with open(a.plane) as f:
            plane = json.load(f)
    else:
        plane = default_plane()
    film = {"type": "hdrfilm", "width": cam.width, "height": cam.height, "rfilter": {"type": "box"}, "pixel_format": "rgb"}
    if a.crop:
        film.update(crop_offset_x=a.crop[0], crop_offset_y=a.crop[1], crop_width=a.crop[2], crop_height=a.crop[3])
    bsdf = mi.load_dict({"type": "diffuse", "reflectance": {
        "type": "bitmap", "bitmap": mi.Bitmap(texture), "raw": True, "filter_type": "bilinear", "wrap_mode": "clamp"}})
    scene = mi.load_dict({
        "type": "scene",
        "integrator": {"type": "path", "max_depth": 2},
        "sensor": {"type": vrtk_sensor.PLUGIN_NAME, "filename": a.camera, "to_world": mi.ScalarTransform4f(),
                   "film": film},
        "plane": {"type": "ply", "filename": _write_ply(plane, a.out), "bsdf": bsdf},
        "light": {"type": "constant", "radiance": {"type": "rgb", "value": [1.0, 1.0, 1.0]}},
    })
    batches = max(1, a.spp // a.batch_spp)
    acc = None
    for k in range(batches):
        img = mi.render(scene, spp=a.batch_spp, seed=k)
        acc = img if acc is None else acc + img
        dr.eval(acc)
    img = acc / batches
    mi.util.write_bitmap(a.out + ".exr", img)
    mi.Bitmap(img).convert(mi.Bitmap.PixelFormat.RGB, mi.Struct.Type.UInt8, srgb_gamma=True).write(a.out + ".png")
    with open(a.out + "_scene.json", "w") as f:
        json.dump({"plane": plane, "texture_size": list(texture.shape), "spp": batches * a.batch_spp, "variant": a.variant,
                   "mitsuba": mi.__version__, "light_radiance": 1.0, "crop": a.crop}, f, indent=2)


def _write_ply(plane, out):
    """The page as an ASCII PLY (positions, texture coordinates; the front towards the camera at the origin)."""
    o, u, v = (np.array(plane[k], dtype=float) for k in ("origin", "u", "v"))
    P = [o, o + u, o + u + v, o + v]
    UV = [(0.0, 0.0), (1.0, 0.0), (1.0, 1.0), (0.0, 1.0)]
    F = [(0, 1, 2), (0, 2, 3)]
    if np.dot(np.cross(u, v), -o) < 0:
        F = [f[::-1] for f in F]
    path = out + "_plane.ply"
    with open(path, "w") as f:
        f.write("ply\nformat ascii 1.0\nelement vertex 4\nproperty float x\nproperty float y\nproperty float z\n"
                "property float u\nproperty float v\nelement face 2\nproperty list uchar int vertex_indices\nend_header\n")
        for p, t in zip(P, UV):
            f.write(" ".join(repr(float(x)) for x in (p[0], p[1], p[2], t[0], t[1])) + "\n")
        for fc in F:
            f.write(f"3 {fc[0]} {fc[1]} {fc[2]}\n")
    return path


if __name__ == "__main__":
    main()
