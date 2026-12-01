# =============================================================================
# vrtk/radiometric_camera/v1.0 ↔ VisualRadiometryToolkitCore's RadiometricCameraModel
# =============================================================================
#
# The model parameters of a radiometric camera, the record a renderer outside Julia evaluates the camera from (the
# Mitsuba 3 sensor shipped in `mitsuba/`, `mitsuba_sensor_plugin()`):
#
# {"schema": "vrtk/radiometric_camera/v1.0", <envelope>,
#  "camera": <VisualGeometryToolkitIO's bounded camera body>,       image_size, K, the lens record (a SplineLens's lattice)
#  "aperture": {"radius": r},                                       r in `units.length`
#  "focus": {"type": "sensor_thin_plate_spline", "nodes": [[x, y], …], "parameters": [t̂₁, …], "unit": "1/m",
#            "system": [[c₁₁, …, c₁N], …, [c₍N+3₎₁, …]]},
#  "vignetting": <the vignetting body>,                             (absent: NoVignetting, V ≡ 1)
#  "spectral_sensitivity": {"type": "broadband"}}
#
#  - `camera`: VisualGeometryToolkitIO's `camera_json` of the geometric camera (a `BoundedCamera`): its image size W × H is
#    the sensor ℐ = [0, W] × [0, H], K in the file's `units.pixel`, the lens record (a SplineLens's backward lattice, its
#    held nodes and controls as stored).
#  - `aperture.radius`: the aperture disc's radius, a length in `units.length` (decimal-exact).
#  - `focus`: the focus surface, the inverse focus distance t̂ as a thin plate spline over the sensor: its nodes (pixels in
#    `units.pixel`), its nodal values t̂ᵢ in 1/m, and `system`, the (N + 3) × N map of the spline system (row by row) that
#    takes the nodal values to the spline's weights and affine part, `(w; a₁, a_x, a_y) = system · t̂` — what an
#    evaluation outside Julia reads instead of solving the system (VisualGeometryToolkitCore's `ThinPlateSplineSystem`
#    of the nodes, `coeff`). The reader rebuilds the system from the nodes and refuses a `system` that differs from it
#    (relative 1e-9).
#  - `vignetting`: the vignetting body ([`VIGNETTING_BODY`](@ref)); absent for a camera without vignetting.
#  - `spectral_sensitivity`: the neutral `BroadbandSensitivity`, each colour channel one effective broadband measurement.
#
# The body is a value on VisualGeometryToolkitIO's style (`JSON.lower(style, camera)`, `JSON.lift(style,
# RadiometricCameraModel, record)`), its table `RADIOMETRIC_CAMERA_BODY`.

const _RADIOMETRIC_CAMERA_SCHEMA = "vrtk/radiometric_camera/v1.0"
const _FOCUS_TYPE = "sensor_thin_plate_spline"
const _INVERSE_METRE = "1/m"
const _SYSTEM_RTOL = 1.0e-9

# The focus body's shape (the table states each field; this, their sizes together).
function _focus_shape(f)
    N = length(f[:nodes])
    length(f[:parameters]) == N || return "the focus surface has $(N) nodes and $(length(f[:parameters])) parameters"
    N >= 3 || return "a focus surface has at least 3 nodes, got $(N)"
    (length(f[:system]) == N + 3 && all(r -> length(r) == N, f[:system])) ||
        return "the focus surface's `system` is (N + 3) × N = $(N + 3) × $(N) (rows of N), got $(length(f[:system])) rows"
    return nothing
end

const _FOCUS_BODY = VgtkIO.object_spec(
    :type => VgtkIO.token_spec(_FOCUS_TYPE), :nodes => VgtkIO.array_spec(VgtkIO.array_spec(VgtkIO.real_spec(); length = 2)),
    :parameters => VgtkIO.array_spec(VgtkIO.real_spec()), :unit => VgtkIO.token_spec(_INVERSE_METRE),
    :system => VgtkIO.array_spec(VgtkIO.array_spec(VgtkIO.real_spec())))
const _SPECTRAL_SENSITIVITY_BODY = VgtkIO.object_spec(:type => VgtkIO.token_spec("broadband"))

const _RADIOMETRIC_CAMERA_REQUIRED = [
    :camera => VgtkIO.body_spec(BoundedCamera),
    :aperture => VgtkIO.object_spec(:radius => VgtkIO.real_spec()),
    :focus => VgtkIO.checked_spec(_FOCUS_BODY, _focus_shape;
        rule = "the focus surface has as many nodes as parameters (N ≥ 3), and its `system` is (N + 3) × N"),
    :spectral_sensitivity => _SPECTRAL_SENSITIVITY_BODY,
]
const _RADIOMETRIC_CAMERA_OPTIONAL = [:vignetting => VIGNETTING_BODY]

"""
    RADIOMETRIC_CAMERA_BODY

The table of the radiometric camera body (a `VisualGeometryToolkitIO` spec): `{"camera": <VisualGeometryToolkitIO's
bounded camera body>, "aperture": {"radius"}, "focus": {"type": "sensor_thin_plate_spline", "nodes", "parameters",
"unit": "1/m", "system"}, "vignetting": <the vignetting body> (optional), "spectral_sensitivity": {"type":
"broadband"}}`. They are the keys of a `vrtk/radiometric_camera` file ([`RADIOMETRIC_CAMERA_KIND`](@ref)), and the table
a kind of another package states for a radiometric camera it embeds, written with `JSON.lower(style, camera)` and read
with `JSON.lift(style, RadiometricCameraModel, record)`.
"""
const RADIOMETRIC_CAMERA_BODY = VgtkIO.object_spec(_RADIOMETRIC_CAMERA_REQUIRED...; optional = _RADIOMETRIC_CAMERA_OPTIONAL)

"""
    RADIOMETRIC_CAMERA_KIND

The `vrtk/radiometric_camera/v1.0` kind (a `VisualGeometryToolkitIO.KindSpec`): the envelope, then the keys of the
[`RADIOMETRIC_CAMERA_BODY`](@ref).
"""
const RADIOMETRIC_CAMERA_KIND = KindSpec(_RADIOMETRIC_CAMERA_SCHEMA, _RADIOMETRIC_CAMERA_REQUIRED, _RADIOMETRIC_CAMERA_OPTIONAL;
                                         package = "VisualRadiometryToolkitIO")

"""
    VisualGeometryToolkitIO.save(path, camera::RadiometricCameraModel; length_unit = mm, provenance = (;))

Export a radiometric camera's model parameters as a `vrtk/radiometric_camera/v1.0` file: its geometric camera (a
VisualGeometryToolkitCore `BoundedCamera`: image size, K and lens record, a `SplineLens`'s lattice included), its
aperture radius in `length_unit` (decimal-exact), its focus surface (the nodes, the inverse focus distances t̂ᵢ in 1/m
and the spline system's map to the spline's coefficients), its vignetting (none for `NoVignetting`) and its spectral
sensitivity, the neutral `BroadbandSensitivity`. Positions in COLMAP pixels (the file's `units.pixel`).

The file is what the Mitsuba 3 sensor of this package ([`mitsuba_sensor_plugin`](@ref)) reads: it evaluates the camera
from it — the ray of a sensor position from an aperture point and the vignetting as the ray's weight.
`VisualGeometryToolkitIO.load(RadiometricCameraModel, path)` gives the same camera back. A geometric camera that is not
a `BoundedCamera` is an `ArgumentError`.
"""
VgtkIO.save(path::AbstractString, camera::RadiometricCameraModel; length_unit::Units = mm, provenance::NamedTuple = (;)) =
    _save_body(path, RADIOMETRIC_CAMERA_KIND, camera, length_unit, provenance)

"""
    VisualGeometryToolkitIO.load(RadiometricCameraModel, path) -> RadiometricCameraModel

Read a `vrtk/radiometric_camera/v1.0` file: the camera `save` wrote, its positions moved from the file's `units.pixel`
into COLMAP pixels and its aperture radius in metres. The focus surface is rebuilt from its nodes and nodal values
(VisualRadiometryToolkitCore's `Focus(FocusSpline(nodes), t̂ᵢ)`); a stated `system` that differs from the nodes' (relative
1e-9) is an `ArgumentError`.
"""
VgtkIO.load(::Type{RadiometricCameraModel}, path::AbstractString) = _load_body(RadiometricCameraModel, path, RADIOMETRIC_CAMERA_KIND)

# The camera's body: its parts on the style (pixels in its frame, lengths in its unit).
function JSON.lower(s::VgioStyle{<:Units}, c::RadiometricCameraModel)
    g = geometric(c)
    g isa BoundedCamera || throw(ArgumentError(
        "save: a radiometric camera record holds a geometric camera bounded by its image (a VisualGeometryToolkitCore BoundedCamera), got a $(typeof(g))"))
    body = (camera = VgtkIO.camera_json(VgtkIO.pixel_frame(s), g; length_unit = s.length_unit),
            aperture = (radius = VgtkIO.write_length(Float64(aperture_radius(c)) * m, s.length_unit),),
            focus = _focus_body(s, focus(c)))
    return merge(body, _vignetting_entry(s, c.vignetting), (spectral_sensitivity = _spectral_sensitivity_body(c.spectral_sensitivity),))
end
_vignetting_entry(::VgioStyle, ::NoVignetting) = (;)
_vignetting_entry(s::VgioStyle, v::AbstractVignetting) = (vignetting = JSON.lower(s, v),)
_spectral_sensitivity_body(::BroadbandSensitivity) = (type = "broadband",)
_spectral_sensitivity_body(x::AbstractSpectralSensitivity) =
    throw(ArgumentError("save: a radiometric camera record holds the broadband spectral sensitivity, got a $(typeof(x))"))

function _focus_body(s::VgioStyle, f::Focus)
    c = _to_file(s)
    nodes = [Float64[n[1] + c[1], n[2] + c[2]] for n in f.nodes]
    return (type = _FOCUS_TYPE, nodes, parameters = Float64.(collect(values(f))), unit = _INVERSE_METRE,
            system = VgtkIO.matrix_rows(FocusSpline(f).coeff))
end

function JSON.lift(s::VgioStyle{<:Units}, ::Type{RadiometricCameraModel}, r::Record)
    g = VgtkIO.camera_from_json(BoundedCamera, VgtkIO.pixel_frame(s), r.camera; length_unit = s.length_unit)
    v = haskey(r, :vignetting) ? JSON.lift(s, AbstractVignetting, r.vignetting::Record) : NoVignetting()
    return RadiometricCameraModel(g, _focus_from_body(s, r.focus::Record), VgtkIO.meters(r.aperture.radius, s.length_unit), v,
                                  BroadbandSensitivity())   # the one spectral sensitivity the table admits
end

function _focus_from_body(s::VgioStyle, b::Record)
    c = _from_file(s)
    spline = FocusSpline([SVector{2, Float64}(Float64(n[1]::Real) + c[1], Float64(n[2]::Real) + c[2]) for n in b.nodes::Vector{Any}])
    stated = VgtkIO.rows_matrix(b.system::Vector{Any})
    isapprox(stated, spline.coeff; rtol = _SYSTEM_RTOL) || throw(ArgumentError(
        "load: the focus surface's `system` is not the spline system of its nodes (relative difference " *
        "$(maximum(abs, stated .- spline.coeff) / maximum(abs, spline.coeff)), more than $(_SYSTEM_RTOL))"))
    return Focus(spline, Float64[Float64(x::Real) for x in b.parameters])
end
