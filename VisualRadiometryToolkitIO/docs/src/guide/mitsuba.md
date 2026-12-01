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
(the sensor) evaluates the focus surface from the stated `system`, without
solving it, while `load` rebuilds the system from the nodes and evaluates
that. So `load` holds the two together: it refuses a file whose `system`
differs from the rebuilt one in any row by more than 1e-9 of that row's
largest entry (the weights' rows are many orders below the affine rows), or
whose stated system evaluates the surface, on a 9 × 9 grid of the image and at
the nodes, more than 1e-9 of the largest nodal value away from the rebuilt
one. The sensor verifies the stated system on reading without solving one:
every surface it gives must interpolate its nodal values and meet the thin
plate spline's side conditions (with A = [U(pᵢ, pⱼ) | 1 xᵢ yᵢ], A · system = I
and [1 x y]ᵀ · w = 0), each entry to 1e-9 of the sum of its products' sizes;
a system that is not its nodes' is refused.

The record is the camera's double-precision model, and holds only what a
reader rebuilds exactly: a camera in another element type (a device copy) is
refused by `save`, and so is a radial vignetting on knots other than its
chart's rule (the body holds no knots). The file's JSON Schema is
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
  in COLMAP pixels (with a crop window, scaled to the window and offset by it).
  The film's reconstruction filter must be the box filter, sampling no border
  (`"rfilter": {"type": "box"}`; hdrfilm's default is a Gaussian): then 𝐩 is
  uniform over the pixel and the pixel's estimate is its footprint's mean. Any
  other filter would mix neighbouring pixels' flux in, and the sensor refuses
  it;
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
by name. A lens coverage and a sensor pitch in the camera body are not read
(a back-projection reads neither).

**What the sensor refuses.** A record of another kind or major version; a key
it does not read, in any minor version (a later minor version without new keys
is read); another pixel frame (the sensor reads COLMAP pixels), lattice layout
or matrix layout; a focus system, nodal-value list or tensor-product knot
vector whose size does not fit; a focus system that is not the spline system
of its nodes; a film of another size than the camera's
image; a reconstruction filter other than the box. A relative `filename` is
resolved through Mitsuba's file resolver (the scene's search path).

**Ray differentials.** `sample_ray_differential` gives the rays of the
sensor positions one pixel to the right and one pixel down, from the same
aperture point: a pixel's footprint, with a film crop or without (Mitsuba's
default steps 1/film size in the crop's sample space, a footprint of crop
size / film size pixels). Where the camera does not image a neighbour (an
absent spline node), that differential is the ray itself.

**What the sensor is not.** It has no `sample_direction` or `eval`, so
integrators that connect paths to the sensor (the particle tracer,
bidirectional methods) do not work with it.

**Parameters and gradients.** The sensor's parameters are Dr.Jit arrays in
`mi.traverse(scene)` under the sensor's id: `aperture_radius` (metres),
`focus.parameters` (the nodal inverse focus distances t̂ᵢ, the record's
order), `lens.controls_x`, `_y`, `_z` (the spline lens's direction controls,
row by row over the lattice, NaN at an absent node) and
`vignetting.control_points` (`vec(control_points)`: a tensor-product
surface's column by column, `Pᵢⱼ` at `i + (j − 1)·nx`; a radial profile's in
order; a log field's, its spline's). `params[key] = value; params.update()`
changes the rays. What is differentiable, checked against finite differences
(the test `mitsuba sensor: its refusals, …`):

- the rays themselves: `sample_ray`'s origin, direction and weight in every
  parameter;
- a render with the `path` or `direct_projective` integrator (Dr.Jit's
  automatic differentiation through the whole render), in every parameter:
  the aperture radius, the focus surface's nodal values, the spline lens's
  three control components and the vignetting's control points;
- a scene parameter (a material, a medium) with the exported camera fixed,
  with any integrator, `prb` and `prbvolpath` included: the camera generates
  the rays and is not itself differentiated — the use of an exported camera to
  estimate a scene.

Not differentiable: the camera's parameters through the radiative
backpropagation integrators (`prb`, `prb_basic`, `prbvolpath`), which
generate their rays with gradients suspended. With a camera parameter's
gradient enabled, `prb` raises ("not attached to the AD graph") and so does
`prb_basic` ("does not depend on the input variable(s)"); `prbvolpath`
renders, with a gradient of 0 for the lens, the aperture and the focus
surface and twice the true gradient for the vignetting. The test pins this
behaviour (Mitsuba 3.9.1), so a release that changes it is seen.
Differentiating the camera through radiative backpropagation would need an
integrator that keeps the ray generation in the gradient.

## The cross-check

The sensor is a second implementation of the camera's evaluation, in
Python: the one exception to the toolkit's one-implementation rule. It
evaluates in double precision in the operations of the Julia code, and the
test `mitsuba sensor: per-pixel cross-check` holds it to
VisualRadiometryToolkitCore ray by ray, on 13 × 11 film samples × 5 aperture
samples of each test camera — spline lenses (one with an absent node, one
whose calibrated area leaves the image's border to the lattice's
continuation), pinholes (one with skew, one with a lens coverage), every
vignetting field (a tensor-product box the image leaves, a radial profile the
image's corners exceed, log fields of both) and none, a focus surface that
varies — with a rigid pose in metres, and for two of them with a film crop, a
scaled pose and a scene in millimetres:

| Compared | Tolerance |
|---|---|
| camera-frame direction (double, both sides) | 1e-12 |
| aperture point | 1e-15 m |
| weight V(𝐩) | 1e-12 relative |
| world ray of Mitsuba's single-precision ray: origin, direction | 1e-6 (1 + ‖t‖), 1e-6 |
| its weight | 1e-6 relative |

It runs wherever a Python with Mitsuba 3 is found (the environment variable
`VRTK_MITSUBA_PYTHON`, else `python3`) and is skipped, saying so, elsewhere;
`VRTK_MITSUBA_VARIANT` picks the variant (`llvm_ad_rgb` by default; the
release gate also runs it in `cuda_ad_rgb` on a GPU). The sensor traces its
evaluation with Dr.Jit's fast math off: with it, the CUDA backend divides by a
square root through an approximate reciprocal square root, about 1e-6 in
double precision.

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
