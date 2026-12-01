# =============================================================================
# Spectral sensitivity — an extension point of a radiometric camera
# =============================================================================
#
# `NoSpectralSensitivity` is the default, and currently the only implementation: the camera is modelled per colour channel
# (a singleton with no parameters, compiled away).
# =============================================================================

"""
    AbstractSpectralSensitivity

An extension point for a camera's per-channel spectral sensitivity: the part of a
[`RadiometricCameraModel`](@ref) held in its field `spectral_sensitivity`. Implementations:
[`NoSpectralSensitivity`](@ref), the default, and currently the only one.
"""
abstract type AbstractSpectralSensitivity end

"""
    NoSpectralSensitivity()

The absent spectral sensitivity, the default of a [`RadiometricCameraModel`](@ref) and currently the only
[`AbstractSpectralSensitivity`](@ref): the camera is modelled per colour channel. It is a singleton with no parameters, so a
camera that holds it is no larger and stays `isbits`.

# Examples
```jldoctest
julia> NoSpectralSensitivity() === NoSpectralSensitivity()
true

julia> isbits(NoSpectralSensitivity())
true
```
"""
struct NoSpectralSensitivity <: AbstractSpectralSensitivity end
