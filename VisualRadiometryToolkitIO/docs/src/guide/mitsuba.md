# Rendering with Mitsuba 3

A radiometric camera (VisualRadiometryToolkitCore's `RadiometricCameraModel`)
is exported as a `vrtk/radiometric_camera/v1.0` file, and the Mitsuba 3 sensor
shipped with this package renders through it: the sensor evaluates the same
camera, so a Mitsuba render sees the scene as the calibrated camera does — its
lens (a spline lens included), its focus surface (the defocus), its aperture
and its vignetting.

## Exporting a camera

`save` writes the camera's model parameters; `load` reads them back:

```julia
import VisualGeometryToolkitIO as VgtkIO
using VisualRadiometryToolkitCore, VisualRadiometryToolkitIO

VgtkIO.save("camera.json", camera)                         # camera::RadiometricCameraModel
VgtkIO.load(RadiometricCameraModel, "camera.json")          # the same camera
```

A calibration that saves its own record (RadiometricCamera's
`rc/radiometric_camera`) holds the camera as its model:
`VgtkIO.save("camera.json", load_radiometric_camera(path).model)`.

The geometric camera must be a VisualGeometryToolkitCore `BoundedCamera` (the
image size is the camera's). The file holds:

| Key | What | Units |
|---|---|---|
| `camera` | VisualGeometryToolkitIO's bounded camera body: `image_size`, `K` (`fx, fy, cx, cy, skew`) and the `lens` record — a spline lens's backward lattice (`area` of the normalized plane, `grid_size`, the held nodes `present`, their `direction` controls row by row) | pixels in `units.pixel` (COLMAP) |
| `aperture.radius` | the aperture disc's radius r | `units.length` (mm by default) |
| `focus` | the focus surface: `type` `"sensor_thin_plate_spline"`, the `nodes` on the sensor, the nodal inverse focus distances t̂ᵢ (`parameters`), and `system`, the (N + 3) × N map from them to the spline's weights and affine part, `(w; a₁, a_x, a_y) = system · t̂` | nodes in pixels, t̂ in 1/m |
| `vignetting` | the vignetting body (a tensor-product, radial or log field, [The kinds](@ref)); absent for `NoVignetting` | unitless |
| `spectral_sensitivity` | `{"type": "broadband"}`: each colour channel one effective broadband measurement | — |

`system` is the spline system of the nodes
(VisualGeometryToolkitCore's `ThinPlateSplineSystem`): a reader outside Julia
evaluates the focus surface from it without solving the system. `load`
rebuilds the system from the nodes and refuses a file whose `system` differs
from it. The file's JSON Schema is
[`vrtk/radiometric_camera/v1.0.json`](../schemas/vrtk/radiometric_camera/v1.0.json).

## The sensor

[`mitsuba_sensor_plugin`](@ref VisualRadiometryToolkitIO.mitsuba_sensor_plugin)
is the path of the sensor, `mitsuba/vrtk_sensor.py` (Python and Dr.Jit).
Mitsuba 3 is installed with `pip install mitsuba`; the sensor runs in its JIT
variants (`llvm_ad_rgb`, `cuda_ad_rgb` and the others of `llvm_ad_*`,
`cuda_ad_*`). Register it after choosing the variant:

```python
import sys, mitsuba as mi
mi.set_variant("llvm_ad_rgb")
sys.path.insert(0, "<the directory of mitsuba_sensor_plugin()>")
import vrtk_sensor; vrtk_sensor.register()

scene = mi.load_dict({
    "type": "scene",
    "sensor": {"type": "vrtk_radiometric", "filename": "camera.json",
               "to_world": mi.ScalarTransform4f(pose),           # camera → world, 4 × 4
               "film": {"type": "hdrfilm", "width": W, "height": H, "rfilter": {"type": "box"}}},
    ...
})
```

The sensor maps a film sample and an aperture sample to a ray as
VisualRadiometryToolkitCore's image formation does:

- the sensor position 𝐩 = the film sample scaled to the image, `[0, W] × [0, H]`
  in COLMAP pixels (a box pixel filter: 𝐩 uniform over the pixel);
- the unit-disc point â from the aperture sample (uniform over the disc) and
  the aperture point 𝐚 = r â in the plane z = 0;
- the direction `normalize(d̂(𝐩) − t̂(𝐩) 𝐚)`, d̂ the unit chief direction of the
  geometric camera and t̂ the focus surface (`backproject(camera, 𝐩, 𝐚)`);
- the ray from 𝐚 along it, moved by the pose (`world_ray`);
- the ray's weight V(𝐩), the vignetting.

The pixel's estimate is then the mean of V(𝐩) L over the pixel and the
aperture disc: the flux of the image formation,
Φ = (1/π) ∫ V(𝐩) ∫ L dâ d𝐩 (the aperture integral pulled back to the unit disc).

**Frames and units.** The sensor's `to_world` is the camera's pose,
camera → world, in the camera frame of the toolkit: x right, y down, z
forward. It is not the frame of Mitsuba's own `perspective` sensor (x left,
y up). The camera's lengths are metres; a scene in another unit states
`scene_units_per_metre` (1000 for millimetres). The film's size must be the
camera's image size.

**Supported lenses.** A spline lens (VisualGeometryToolkitCore's
`SplineLens`; a position whose window holds an absent node gets weight 0) and
the perspective lens (`{"perspective": []}`). Another lens record is refused
by name.

**Differentiable.** The sensor's parameters — the spline lens's controls
(`lens.controls_x`, `_y`, `_z`), the focus surface's nodal values
(`focus.parameters`), the vignetting's control points
(`vignetting.control_points`) and the aperture radius (`aperture_radius`) —
are Dr.Jit arrays in `mi.traverse(scene)`, so a differentiable render
(`prb`, `prbvolpath`) reaches them.

## The cross-check

The sensor is a second implementation of the camera's evaluation, in
Python: the one exception to the toolkit's one-implementation rule. It
evaluates in double precision in the operations of the Julia code, and the
test `mitsuba sensor: per-pixel cross-check` holds it to
VisualRadiometryToolkitCore ray by ray, on 13 × 11 film samples × 5 aperture
samples of each test camera (a spline lens with an absent node and a pinhole;
every vignetting field and none; a focus surface that varies):

| Compared | Tolerance |
|---|---|
| camera-frame direction (double, both sides) | 1e-12 |
| aperture point | 1e-15 m |
| weight V(𝐩) | 1e-12 relative |
| world ray of Mitsuba's single-precision ray: origin, direction | 1e-6 (1 + ‖t‖), 1e-6 |
| its weight | 1e-6 relative |

It runs wherever a Python with Mitsuba 3 is found (the environment variable
`VRTK_MITSUBA_PYTHON`, else `python3`) and is skipped, saying so, elsewhere;
`VRTK_MITSUBA_VARIANT` picks the variant (`llvm_ad_rgb` by default; on a GPU,
`cuda_ad_rgb` holds the same tolerances).

## A render, end to end

`examples/mitsuba_render.jl` exports a camera and renders a textured
checkerboard plane at a known pose through the sensor
(`mitsuba/render_plane.py`):

```
julia --project=VisualRadiometryToolkitIO VisualRadiometryToolkitIO/examples/mitsuba_render.jl \
      [camera.json] --out render --python /path/to/venv/bin/python
```

Without a camera file it builds a small spline-lens camera; with one, it
renders that camera. It writes the exported camera, the scene description,
the render (`render.exr`, linear) and a preview (`render.png`).
