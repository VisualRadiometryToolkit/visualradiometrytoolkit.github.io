"""
    VisualRadiometryToolkitIO

The file formats of the Visual Radiometry Toolkit: the radiometric types of
VisualRadiometryToolkitCore saved and loaded as self-describing files, in the
envelope and under the schema rules of VisualGeometryToolkitIO.

Four kinds, each the serialization of one VisualRadiometryToolkitCore type,
read and written by VisualGeometryToolkitIO's two verbs (this package adds the
methods; `import VisualGeometryToolkitIO as VgtkIO`):

| kind | value | read | written |
|---|---|---|---|
| `vgio/vignetting/v2.0` | an `AbstractVignetting` (tensor-product, radial or log field) | `VgtkIO.load(AbstractVignetting, path)` | `VgtkIO.save(path, v)` |
| `vgio/environment_light/v2.0` | an `EnvironmentLight` of a `SphericalHarmonicMap` | `VgtkIO.load(EnvironmentLight, path)` | `VgtkIO.save(path, light)` |
| `vgio/radial_profile/v1.0` | a `BinnedRadialProfile` | `VgtkIO.load(BinnedRadialProfile, path)` | `VgtkIO.save(path, p)` |
| `vrtk/radiometric_camera/v1.0` | a `RadiometricCameraModel` (its model parameters) | `VgtkIO.load(RadiometricCameraModel, path)` | `VgtkIO.save(path, camera)` |

The radiometric camera's file is the export of a camera to a renderer outside
Julia: the Mitsuba 3 sensor shipped with this package
([`mitsuba_sensor_plugin`](@ref)) evaluates the camera from it.

The `vgio/` kinds were VisualGeometryToolkitIO's up to its 0.10 and keep their schema
names, so every file written before the move loads here, bit for bit; a
`vgio/vignetting/v1` or `vgio/environment_light/v1` file reads through its
version step. Each body is a value on VisualGeometryToolkitIO's `VgioStyle`
(`JSON.lower(style, value)`, `JSON.lift(style, T, record)`), so another
package's record nests it, and each kind's table is public for a record that
embeds the body ([`VIGNETTING_BODY`](@ref), [`ENVIRONMENT_LIGHT_BODY`](@ref),
[`RADIAL_PROFILE_BODY`](@ref), [`RADIOMETRIC_CAMERA_BODY`](@ref)).
"""
module VisualRadiometryToolkitIO

import VisualGeometryToolkitCore as VgtkCore
import VisualGeometryToolkitIO as VgtkIO

using JSON: JSON
using StaticArrays: SVector
using FlexUnits: Units
using VisualGeometryToolkitCore: PixelFrame, BaseQuantity, BoundedCamera, SplineLens, extent, clamped_knots, tag_of, has_units, m, mm
using VisualGeometryToolkitIO: VgioStyle, Record, KindSpec
using VisualRadiometryToolkitCore: AbstractVignetting, TensorProductVignetting, RadialVignetting, LogVignetting, log_spline,
    VIGNETTING_TAGS, RADIAL_CHART_TAGS, ProjectiveChart, radial_chart, field_radius, knot_vectors, spline_degree, control_points, with_control_points,
    n_control_points, projective_knots,
    EnvironmentLight, SphericalHarmonicMap, coefficients, max_degree, BinnedRadialProfile,
    RadiometricCameraModel, Focus, FocusSpline, NoVignetting, AbstractSpectralSensitivity, BroadbandSensitivity, geometric, focus,
    aperture_radius, n_nodes, inverse_focus_distance

# -----------------------------------------------------------------------------
# What every kind here shares
# -----------------------------------------------------------------------------

# The pixel frame VisualRadiometryToolkitCore's values hold their positions in (a field's knots and centre, a profile's
# centre): COLMAP pixels, `PixelFrame{:colmap}`. A file in another frame moves them by the frames' offset on the way in and out.
_to_file(s::VgioStyle) = VgtkIO.pixel_frame_offset(PixelFrame{:colmap}, VgtkIO.pixel_frame(s))
_from_file(s::VgioStyle) = VgtkIO.pixel_frame_offset(VgtkIO.pixel_frame(s), PixelFrame{:colmap})


# Where the published JSON Schemas of these kinds live (docs/src/schemas, at the path of each schema string).
const _SCHEMA_SITE = "https://visualradiometrytoolkit.github.io/schemas/"

# A kind whose file is the envelope and ONE key, the value's body (the vignetting's `vignetting`, the radial profile's
# `profile`): written on the canonical style (COLMAP pixels, no length), and read back on the style the file declares.
function _save_keyed(path::AbstractString, kind::KindSpec, key::Symbol, value, provenance::NamedTuple)
    s = VgioStyle()
    VgtkIO.write_kind(path, kind, NamedTuple{(key,)}((JSON.lower(s, value),)); style = s, provenance)
    return nothing
end
function _load_keyed(::Type{T}, path::AbstractString, kind::KindSpec, key::Symbol) where {T}
    d = VgtkIO.read_kind(path, kind)
    return JSON.lift(VgioStyle(d), T, d[key]::Record)
end
# A kind whose file is the envelope and the value's body as its keys (the environment light's, the radiometric
# camera's): written on the style of the lengths in `length_unit`, and read back on the style the file declares.
function _save_body(path::AbstractString, kind::KindSpec, value, length_unit::Units, provenance::NamedTuple)
    s = VgioStyle(; length_unit)
    VgtkIO.write_kind(path, kind, JSON.lower(s, value); style = s, provenance)
    return nothing
end
function _load_body(::Type{T}, path::AbstractString, kind::KindSpec) where {T}
    d = VgtkIO.read_kind(path, kind)
    return JSON.lift(VgioStyle(d), T, d::Record)
end
# The version step of a record written before VisualGeometryToolkitIO 0.10: its envelope as `schema`'s, and its `key`
# carried over by `carry`.
function _migrated(old::AbstractDict, schema::AbstractString, key::AbstractString, carry)
    t = VgtkIO.migrate_envelope(old, schema)
    t[key] = carry(t[key])
    return t
end

include("vignetting_schema.jl")         # vgio/vignetting/v2.0 ↔ an AbstractVignetting; the v1 step
include("environment_light_schema.jl")  # vgio/environment_light/v2.0 ↔ an EnvironmentLight; the v1 step
include("radial_profile_schema.jl")     # vgio/radial_profile/v1.0 ↔ a BinnedRadialProfile
include("radiometric_camera_schema.jl") # vrtk/radiometric_camera/v1.0 ↔ a RadiometricCameraModel (the Mitsuba 3 sensor's input)

"""
    mitsuba_sensor_plugin() -> String

The path of the Mitsuba 3 sensor plugin shipped with this package (`mitsuba/vrtk_sensor.py`, Python and Dr.Jit): the
sensor `vrtk_radiometric`, which reads a `vrtk/radiometric_camera/v1.0` file (`VisualGeometryToolkitIO.save(path,
camera::RadiometricCameraModel)`) and generates the camera's rays — a film sample's sensor position and an aperture
sample's point on the aperture disc to the world ray, the vignetting as the ray's weight, a box pixel filter. Load it in
Python with `importlib` from this path (or add its directory to `sys.path` and `import vrtk_sensor`), then call
`vrtk_sensor.register()` after `mitsuba.set_variant`.
"""
mitsuba_sensor_plugin() = joinpath(dirname(@__DIR__), "mitsuba", "vrtk_sensor.py")

"""
    json_schemas() -> Vector{Pair{String, JSON.Object}}

The JSON Schemas (draft 2020-12) of this package's kinds, each generated from
the kind's table (`VisualGeometryToolkitIO.json_schema`): `path => schema`,
`path` the schema string followed by `.json` (`vgio/vignetting/v2.0.json`,
`vrtk/radiometric_camera/v1.0.json`), the
schema's `\$id` that path below `https://visualradiometrytoolkit.github.io/schemas/`.
`JSON.json(schema; pretty = 4)` is the published file (docs/src/schemas).
"""
json_schemas() = [schema * ".json" => VgtkIO.json_schema(kind; id_base = _SCHEMA_SITE)
                  for (schema, kind) in (_ENVIRONMENT_LIGHT_SCHEMA => ENVIRONMENT_LIGHT_KIND, _RADIAL_PROFILE_SCHEMA => RADIAL_PROFILE_KIND,
                                         _VIGNETTING_SCHEMA => VIGNETTING_KIND, _RADIOMETRIC_CAMERA_SCHEMA => RADIOMETRIC_CAMERA_KIND)]

# -----------------------------------------------------------------------------
# The kinds' methods of VisualGeometryToolkitIO's functions (its declared extension points), each from ONE definition
# -----------------------------------------------------------------------------

# `save` and `load` of a kind whose file holds one key (the environment light's, whose keys are its body's, are its own).
for (T, kind, key, save_doc, load_doc) in (
        (:AbstractVignetting, :VIGNETTING_KIND, :vignetting, _VIGNETTING_SAVE_DOC, _VIGNETTING_LOAD_DOC),
        (:BinnedRadialProfile, :RADIAL_PROFILE_KIND, :profile, _RADIAL_PROFILE_SAVE_DOC, _RADIAL_PROFILE_LOAD_DOC),
    )
    @eval begin
        @doc $save_doc VgtkIO.save(path::AbstractString, value::$T; provenance::NamedTuple = (;)) =
            _save_keyed(path, $kind, $(QuoteNode(key)), value, provenance)
        @doc $load_doc VgtkIO.load(::Type{$T}, path::AbstractString) = _load_keyed($T, path, $kind, $(QuoteNode(key)))
    end
end

# The version steps of VisualGeometryToolkitIO 0.9's files: the record step (`migrate_record` runs it on load) and its
# file form (`vgio_migrate`: through `load` and `save`; `length_unit` whether the kind's `save` takes one — a
# vignetting file holds no length). vgio/vignetting/v1: the body's own step (`migrate_vignetting_body`).
# vgio/environment_light/v1: its coefficients' radiance "relative", as v1 left them in the caller's units; the map's
# `l_max` → `max_degree`, the type's name.
for (old, schema, T, kind, key, carry, what, length_unit) in (
        ("vgio/vignetting/v1", :_VIGNETTING_SCHEMA, :AbstractVignetting, :VIGNETTING_KIND, "vignetting", :migrate_vignetting_body, "the vignetting field", false),
        ("vgio/environment_light/v1", :_ENVIRONMENT_LIGHT_SCHEMA, :EnvironmentLight, :ENVIRONMENT_LIGHT_KIND, "map", :_light_map_v2, "the environment light", true),
    )
    @eval begin
        VgtkIO.migrate_schema(::Val{Symbol($old)}, record::AbstractDict) = _migrated(record, $schema, $key, $carry)
        VgtkIO.migrate_schema(::Val{Symbol($old)}, src::AbstractString, dst::AbstractString) =
            VgtkIO.migrate_file($T, $kind, src, dst; what = $what, length_unit = $length_unit)
    end
end

# A listed file of each kind, for `VisualGeometryToolkitIO.validate` and a calibration manifest: the owner of a `vgio`
# kind that moved is keyed by the kind (VisualGeometryToolkitIO's `validate_record`).
for (key, kind) in (Symbol("vgio/vignetting") => :VIGNETTING_KIND, Symbol("vgio/environment_light") => :ENVIRONMENT_LIGHT_KIND,
                    Symbol("vgio/radial_profile") => :RADIAL_PROFILE_KIND)
    @eval VgtkIO.validate_record(::Val{$(QuoteNode(key))}, path::AbstractString, schema::AbstractString) = (VgtkIO.read_kind(path, $kind); nothing)
end
# This package's own kinds (the owner `vrtk`): a listed file of each, for a calibration manifest (VisualGeometryToolkitIO's
# `validate_record`, keyed by the schema's owner).
function VgtkIO.validate_record(::Val{:vrtk}, path::AbstractString, schema::AbstractString)
    kind = startswith(schema, "vrtk/radiometric_camera/") ? RADIOMETRIC_CAMERA_KIND :
           throw(ArgumentError("$(path): $(repr(schema)) is not a kind of VisualRadiometryToolkitIO (vrtk/radiometric_camera)"))
    VgtkIO.read_kind(path, kind)
    return nothing
end

public VIGNETTING_KIND, ENVIRONMENT_LIGHT_KIND, RADIAL_PROFILE_KIND, RADIOMETRIC_CAMERA_KIND   # the kinds: each one's schema and table (a VisualGeometryToolkitIO KindSpec)
public VIGNETTING_BODY, ENVIRONMENT_LIGHT_BODY, RADIAL_PROFILE_BODY, RADIOMETRIC_CAMERA_BODY   # the tables of the bodies, for a record of another package that embeds one
public mitsuba_sensor_plugin     # the path of the Mitsuba 3 sensor that renders through a vrtk/radiometric_camera file
public migrate_vignetting_body   # a vgio/vignetting/v1 body as the v2.0 one: the part of another package's version step that is this kind's
public json_schemas              # the published JSON Schemas of the kinds

end # module
