# VisualRadiometryToolkitIO changelog

## 0.2.1

- **Julia 1.13.4 or newer** (`julia = "1.13.4"`, was `"1.13"`), the stack's one Julia floor. On Julia 1.13.0 (macOS,
  Apple silicon) NLLSsolver 5.3.4's `updatesymA!` raises an `ArgumentError` from `Base.unaliascopy` of a
  `StaticArrays.SizedArray` under VisualGeometryToolkitCore's Levenberg–Marquardt route; on the same runners Julia
  1.13.4 runs it without error (RadiometricCamera 0.6.2, General #178313's review). The test and docs environments carry
  the same floor. No API change, no record change.
- `mitsuba/selftest.py` takes the pinhole fixture's K from the sensor's own reading of the record (its `Kinv`) instead
  of parsing the camera body a second time; the Mitsuba sensor stays the one Python reader of the camera body (the
  owner's exception of 2026-12-01). No file, schema or result changes.

## 0.2.0

The export of a radiometric camera to a renderer outside Julia, and a Mitsuba 3 sensor that renders through it.

- **`vrtk/radiometric_camera/v1.0`**, a new kind: a `RadiometricCameraModel`'s model parameters — its geometric camera
  (VisualGeometryToolkitIO's bounded camera body: image size, K, the lens record, a spline lens's lattice included), its
  aperture radius, its focus surface (nodes, nodal inverse focus distances and the spline system's map to the spline's
  coefficients, so a reader outside Julia evaluates it without a solve; `load` checks it against the nodes' system, row
  by row and in the surface it evaluates), its vignetting (absent for `NoVignetting`; a radial profile on its chart's
  knots: the body holds none) and
  its spectral sensitivity, the broadband one. `VgtkIO.save(path, camera)` and `VgtkIO.load(RadiometricCameraModel,
  path)`; the kind's table `RADIOMETRIC_CAMERA_KIND` and the body's `RADIOMETRIC_CAMERA_BODY`; its JSON Schema.
- **The Mitsuba 3 sensor** `vrtk_radiometric` (`mitsuba/vrtk_sensor.py`, Python and Dr.Jit; its path
  `mitsuba_sensor_plugin()`): a film sample and an aperture sample to the camera's ray, the vignetting as the ray's
  weight, a box pixel filter (another filter is refused), ray differentials of one pixel (a film crop or none); its rays
  are differentiable in the camera's parameters, and so is a render with the `path` and `direct_projective` integrators
  (the radiative backpropagation integrators differentiate the scene with the camera fixed, not the camera: the guide
  states, and the test pins, what they do). It refuses a record it cannot honour (an unknown key, layout or size, a
  focus system that is not its nodes'). It is a second implementation of the
  camera's evaluation (the owner's exception to the one-implementation rule, 2026-12-01), held to
  VisualRadiometryToolkitCore ray by ray by the test `mitsuba sensor: per-pixel cross-check`.
- `examples/mitsuba_render.jl` and `mitsuba/render_plane.py`: export a camera and render a textured plane through it.
- The `save` and `load` of a kind whose file is the value's body (the environment light's, the camera's) are one
  implementation.

## 0.1.3

On VisualRadiometryToolkitCore 0.3 (`[compat]` `"0.3.0"`). Its one breaking change renames the camera's default
spectral sensitivity (`BroadbandSensitivity`); no record of this package holds it. No public name, schema or file
changes.

## 0.1.2

On VisualGeometryToolkitCore 0.14 and VisualGeometryToolkitIO 0.12 (`[compat]` `"0.14"`, `"0.12"`): the releases
that move estimation to `solve(problem, algorithm)` and carry a fit record through IO's style codec. This package
reads and writes no fit record. The pixel frame of the values is spelled `PixelFrame{:colmap}` where it is used, not
held in a private `const` (VisualGeometryToolkitCore 0.14's naming rule R20: no `const` names one concrete
instantiation of a stack type).

On VisualRadiometryToolkitCore 0.2 (`[compat]` `"0.2"`). Its breaking changes to a textured target (its facing, its
centre's name) touch no record of this package. A radial chart is a type there, so the vignetting and radial-profile
bodies read and write it through VisualRadiometryToolkitCore's `RADIAL_CHART_TAGS`. No public name, schema or file
changes: the stored `chart` strings and every file are as before. The chart's tag is one spec, shared by the two
bodies.

## 0.1.1

On VisualGeometryToolkitCore 0.13 and VisualGeometryToolkitIO 0.11.2 (`[compat]` `"0.13"`, `"0.11.2"`): Core's
release adds the artifact store and removes the spherical spline and the dilogarithm, which this package does not
use. The tests read a body nested in another record and edit a record into one its reader refuses through
VisualGeometryToolkitIO's `nested_roundtrip` and `edited_copy` (0.11.2), no copy of their own. No source changed.

## 0.1.0

The first release. The package holds the file kinds of VisualRadiometryToolkitCore's vignetting fields, environment
lights and measured radial profiles. The kinds came from VisualGeometryToolkitIO (its 0.10 and earlier held them; its
0.11.0 refuses a file of these kinds and names this package), with the types they hold, which came from
VisualGeometryToolkitCore to VisualRadiometryToolkitCore. No schema name and no file changes: every file written
before the move loads here. Migration from VisualGeometryToolkitIO 0.10: load this package; the calls are the same
(`load(AbstractVignetting, path)`, `save(path, v)`, with the types imported from VisualRadiometryToolkitCore). It
depends on VisualGeometryToolkitCore 0.12, VisualGeometryToolkitIO 0.11 and VisualRadiometryToolkitCore 0.1.

- **`vgio/vignetting/v2.0`** (an `AbstractVignetting`), **`vgio/environment_light/v2.0`** (an `EnvironmentLight` of a
  `SphericalHarmonicMap`) and **`vgio/radial_profile/v1.0`** (a `BinnedRadialProfile`): each kind's table
  (`VIGNETTING_KIND`, `ENVIRONMENT_LIGHT_KIND`, `RADIAL_PROFILE_KIND`: VisualGeometryToolkitIO `KindSpec`s), its
  `load` and `save` (methods of VisualGeometryToolkitIO's two verbs), the bodies' `JSON.lower`/`JSON.lift` on
  `VgioStyle`, and the bodies' tables for a record of another package that embeds one (`VIGNETTING_BODY`,
  `ENVIRONMENT_LIGHT_BODY`, `RADIAL_PROFILE_BODY`).
- The version steps of `vgio/vignetting/v1` and `vgio/environment_light/v1` (VisualGeometryToolkitIO 0.9's files),
  read on load and rewritten by `vgio_migrate`; `migrate_vignetting_body`, the vignetting body's step for a record of
  another package that embeds a v1 body.
- `validate_record` methods, so VisualGeometryToolkitIO's `validate` and calibration manifests check these kinds'
  files.
- The kinds' JSON Schemas (`json_schemas()`, published under `docs/src/schemas`; their `$id` below
  `https://visualradiometrytoolkit.github.io/schemas/`).
