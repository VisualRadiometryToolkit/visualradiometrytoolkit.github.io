# =============================================================================
# Spectral sensitivity — an extension point of a radiometric camera
# =============================================================================
#
# `BroadbandSensitivity` is the default, and currently the only implementation: each colour channel is one effective
# broadband measurement, the spectrum integrated out (a singleton with no parameters, compiled away).
# =============================================================================

"""
    AbstractSpectralSensitivity

An extension point for a camera's per-channel spectral sensitivity: the part of a
[`RadiometricCameraModel`](@ref) held in its field `spectral_sensitivity`. Implementations:
[`BroadbandSensitivity`](@ref), the default, and currently the only one.
"""
abstract type AbstractSpectralSensitivity end

"""
    BroadbandSensitivity()

The broadband spectral sensitivity, the default of a [`RadiometricCameraModel`](@ref) and currently the only
[`AbstractSpectralSensitivity`](@ref): each colour channel is one effective broadband measurement, the spectrum integrated
out. It does not mean the camera has no spectral sensitivity. It is a singleton with no parameters, so a camera that holds
it is no larger and stays `isbits`.

# Examples
```jldoctest
julia> BroadbandSensitivity() === BroadbandSensitivity()
true

julia> isbits(BroadbandSensitivity())
true
```
"""
struct BroadbandSensitivity <: AbstractSpectralSensitivity end
