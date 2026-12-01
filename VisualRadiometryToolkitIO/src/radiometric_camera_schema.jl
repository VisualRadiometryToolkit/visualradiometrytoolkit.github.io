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
#    of the nodes, `coeff`). The reader rebuilds the system from the nodes and refuses a `system` that differs from it,
#    row by row or in the surface it evaluates (`_focus_from_body`).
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
`VisualGeometryToolkitIO.load(RadiometricCameraModel, path)` gives the same camera back. The record is the camera's
double-precision model and holds only what a reader rebuilds: each of these is an `ArgumentError` — a geometric camera
that is not a `BoundedCamera`; a part in another element type than `Float64` (a device copy: export the Float64
camera); a radial vignetting on knots other than its chart's rule (the vignetting body holds no knots).
"""
VgtkIO.save(path::AbstractString, camera::RadiometricCameraModel; length_unit::Units = mm, provenance::NamedTuple = (;)) =
    _save_body(path, RADIOMETRIC_CAMERA_KIND, camera, length_unit, provenance)

"""
    VisualGeometryToolkitIO.load(RadiometricCameraModel, path) -> RadiometricCameraModel

Read a `vrtk/radiometric_camera/v1.0` file: the camera `save` wrote, its positions moved from the file's `units.pixel`
into COLMAP pixels and its aperture radius in metres. The focus surface is rebuilt from its nodes and nodal values
(VisualRadiometryToolkitCore's `Focus(FocusSpline(nodes), t̂ᵢ)`). The stated `system` is what a reader outside Julia
evaluates instead, so it must be the rebuilt one: a row of it more than 1e-9 of the row's largest entry away, or a
stated system whose surface is more than 1e-9 of the largest nodal value away from the rebuilt one (on a 9 × 9 grid of
the image and at the nodes), is an `ArgumentError` naming which.
"""
VgtkIO.load(::Type{RadiometricCameraModel}, path::AbstractString) = _load_body(RadiometricCameraModel, path, RADIOMETRIC_CAMERA_KIND)

# The camera's body: its parts on the style (pixels in its frame, lengths in its unit).
function JSON.lower(s::VgioStyle{<:Units}, c::RadiometricCameraModel)
    g = geometric(c)
    g isa BoundedCamera || throw(ArgumentError(
        "save: a radiometric camera record holds a geometric camera bounded by its image (a VisualGeometryToolkitCore BoundedCamera), got a $(typeof(g))"))
    _check_double(c)
    _check_rebuilt(c.vignetting)
    body =(camera = VgtkIO.camera_json(VgtkIO.pixel_frame(s), g; length_unit = s.length_unit),
            aperture = (radius = VgtkIO.write_length(Float64(aperture_radius(c)) * m, s.length_unit),),
            focus = _focus_body(s, focus(c)))
    return merge(body, _vignetting_entry(s, c.vignetting), (spectral_sensitivity = _spectral_sensitivity_body(c.spectral_sensitivity),))
end
# The record is the camera's double-precision model: what a reader (this package's `load`, the Mitsuba sensor) evaluates
# is what the camera in memory evaluates. A camera in another element type (a device copy, `convert_eltype(Float32, …)`,
# whose focus surface keeps the coefficients it was converted with) is refused, naming the double-precision camera. The
# geometric camera is asked through VisualGeometryToolkitCore's `convert_eltype`, which every camera model answers (a
# central `CameraModel` of either intrinsics, a `NoncentralSplineModel`): it is double precision when its Float64 copy
# is a value of its own type.
function _check_double(c::RadiometricCameraModel)
    g = VgtkCore.model(geometric(c))
    parts = ("the aperture radius" => (typeof(aperture_radius(c)), Float64),
             "the focus surface" => (eltype(values(focus(c))), Float64),
             "the geometric camera" => (typeof(g), typeof(VgtkCore.convert_eltype(Float64, g))),
             "the vignetting" => c.vignetting isa NoVignetting ? (Float64, Float64) : (eltype(control_points(c.vignetting)), Float64))
    for (what, (T, D)) in parts
        T === D || throw(ArgumentError(
            "save: a radiometric camera record holds the camera's double-precision model; $(what) is $(T): export the Float64 camera"))
    end
    return nothing
end
# The vignetting a reader rebuilds: a radial profile's knots are not in its body (its chart's rule rebuilds them), so a
# profile on other knots would read back, and render, as another field; it is refused.
_check_rebuilt(::AbstractVignetting) = nothing
_check_rebuilt(v::LogVignetting) = _check_rebuilt(log_spline(v))
function _check_rebuilt(v::RadialVignetting)
    n, p = n_control_points(v), only(spline_degree(v))
    rule = radial_chart(v) isa ProjectiveChart ? projective_knots(n, p) : clamped_knots(n, p, 0.0, 1.0)
    only(knot_vectors(v)) == rule || throw(ArgumentError(
        "save: the radial vignetting's knots are not its chart's rule (the record holds no knots: a reader rebuilds " *
        "$(radial_chart(v) isa ProjectiveChart ? "projective_knots" : "clamped_knots") of its $(n) control points of degree $(p)); " *
        "refit it on its chart's knots"))
    return nothing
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
    return RadiometricCameraModel(g, _focus_from_body(s, r.focus::Record, extent(g)), VgtkIO.meters(r.aperture.radius, s.length_unit), v,
                                  BroadbandSensitivity())   # the one spectral sensitivity the table admits
end

# The focus surface of a body: rebuilt from its nodes and nodal values (the one path, `Focus(FocusSpline(nodes), t̂ᵢ)`). The
# stated `system` is what an evaluation outside Julia reads instead, so it must be the nodes' system: row by row (each row
# against its own size: the weights' rows are σ²-scaled, many orders below the affine rows), and in what it evaluates —
# the surface of the stated system's coefficients against the rebuilt one on a 9 × 9 grid of the image `ext` and at the nodes.
function _focus_from_body(s::VgioStyle, b::Record, ext)
    c = _from_file(s)
    spline = FocusSpline([SVector{2, Float64}(Float64(n[1]::Real) + c[1], Float64(n[2]::Real) + c[2]) for n in b.nodes::Vector{Any}])
    f = Focus(spline, Float64[Float64(x::Real) for x in b.parameters])
    stated = VgtkIO.rows_matrix(b.system::Vector{Any})
    for r in axes(stated, 1)
        δ = maximum(abs, view(stated, r, :) .- view(spline.coeff, r, :))
        δ <= _SYSTEM_RTOL * maximum(abs, view(spline.coeff, r, :)) || throw(ArgumentError(
            "load: row $r of the focus surface's `system` is not the spline system of its nodes: it differs by $(δ), more " *
            "than $(_SYSTEM_RTOL) of the row's largest entry"))
    end
    N = n_nodes(f)
    wa = stated * values(f)
    g = Focus{Float64, N}(f.nodes, f.t̂_i, SVector{N}(wa[1:N]), SVector{3}(wa[(N + 1):(N + 3)]))   # the stated system's surface
    W, H = ext
    points = vcat(collect(f.nodes), [SVector(W * i / 8, H * j / 8) for i in 0:8 for j in 0:8])
    scale = maximum(abs, values(f))
    δ = maximum(p -> abs(inverse_focus_distance(g, p) - inverse_focus_distance(f, p)), points)
    δ <= _SYSTEM_RTOL * scale || throw(ArgumentError(
        "load: the focus surface's `system` evaluates the surface $(δ) 1/m away from the spline system of its nodes, more than " *
        "$(_SYSTEM_RTOL) of its largest nodal value"))
    return f
end
