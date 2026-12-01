# Export a radiometric camera and render a textured plane through it with Mitsuba 3, end to end.
#
#   julia --project=VisualRadiometryToolkitIO VisualRadiometryToolkitIO/examples/mitsuba_render.jl [CAMERA.json]
#         [--out PREFIX] [--python PYTHON] [--variant llvm_ad_rgb] [--spp 64]
#
# CAMERA.json: a vrtk/radiometric_camera/v1.0 file (`VisualGeometryToolkitIO.save(path, camera)`); without one the driver
# builds a 640 × 480 spline-lens camera (a distorted lattice, focused at 2 m, a 2 mm aperture, a radial vignetting). It
# writes PREFIX_camera.json (the exported camera), then runs the sensor's render script (mitsuba/render_plane.py: a
# checkerboard page 2 m in front of the camera under a constant light) with PYTHON (default: VRTK_MITSUBA_PYTHON, else
# python3), which writes PREFIX.exr, PREFIX.png and PREFIX_scene.json.

import VisualGeometryToolkitIO as VgtkIO
import VisualGeometryToolkitCore as VgtkCore
using VisualRadiometryToolkitCore: RadiometricCameraModel, RadialVignetting, with_control_points
using VisualRadiometryToolkitIO: mitsuba_sensor_plugin
using StaticArrays: SVector

function demo_camera(; W = 640, H = 480)
    gw, gh = 18, 14                                                       # a distorted lattice of direction controls
    C = [begin
             x = 1.1 * (j - (gw + 1) / 2) / ((gw - 1) / 2); y = 0.82 * (i - (gh + 1) / 2) / ((gh - 1) / 2); r2 = x^2 + y^2
             SVector(x * (1 - 0.12r2), y * (1 - 0.12r2), 1.0)
         end for i in 1:gh, j in 1:gw]
    geometric = VgtkCore.BoundedCamera(VgtkCore.CameraModel(VgtkCore.SplineLens, C, VgtkCore.Size2(W, H)), VgtkCore.Size2(W, H))
    v = with_control_points(RadialVignetting(8, geometric), [1.0, 1.0, 0.98, 0.94, 0.88, 0.8, 0.7, 0.6])
    return RadiometricCameraModel(geometric; focus = 2.0, aperture_radius = 0.002, vignetting = v)
end

function main(args)
    opts = Dict("--out" => "render", "--python" => get(ENV, "VRTK_MITSUBA_PYTHON", "python3"), "--variant" => "llvm_ad_rgb", "--spp" => "64")
    positional = String[]
    i = 1
    while i <= length(args)
        if haskey(opts, args[i])
            opts[args[i]] = args[i + 1]; i += 2
        else
            push!(positional, args[i]); i += 1
        end
    end
    camera = isempty(positional) ? demo_camera() : VgtkIO.load(RadiometricCameraModel, only(positional))
    out = opts["--out"]
    exported = out * "_camera.json"
    VgtkIO.save(exported, camera; provenance = (driver = "examples/mitsuba_render.jl",))
    script = joinpath(dirname(mitsuba_sensor_plugin()), "render_plane.py")
    run(`$(opts["--python"]) $script $exported $out --variant $(opts["--variant"]) --spp $(opts["--spp"])`)
    println("wrote $exported, $out.exr, $out.png, $(out)_scene.json")
    return nothing
end

main(ARGS)
