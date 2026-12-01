# The Mitsuba 3 sensor (mitsuba/vrtk_sensor.py) against VisualRadiometryToolkitCore, ray by ray: the PERMANENT guard of the
# sensor's second implementation of the camera's evaluation (the owner's exception to the one-implementation rule,
# 2026-12-01). On a grid of film samples × aperture samples of each test camera (a spline lens with an absent node, a
# pinhole; every vignetting field and none; a focus surface that varies), the sensor's rays and weights are compared with
# VisualRadiometryToolkitCore's `backproject(camera, 𝐩, 𝐚)`, `world_ray` and the vignetting at the SAME sensor position 𝐩
# and unit-disc point â (the ones the sensor evaluated, read back in double precision):
#
#   camera frame (double precision, both sides):  direction ≤ 1e-12, aperture point ≤ 1e-15 m, weight ≤ 1e-12 relative,
#                                                 the same rays imaged (an absent spline node: NaN here, invalid there)
#   world ray (Mitsuba's single-precision ray):   origin ≤ 1e-6 (1 + |t|), direction ≤ 1e-6, weight ≤ 1e-6 relative
#
# It runs where a Python with Mitsuba 3 is found (VRTK_MITSUBA_PYTHON, else `python3`) and is skipped, saying why, where
# none is (a gate that sets VRTK_MITSUBA_REQUIRED fails instead). VRTK_MITSUBA_VARIANT picks the variant (default llvm_ad_rgb); VRTK_CROSSCHECK_REPORT names a file the
# measured errors are written to.

@testitem "mitsuba sensor: per-pixel cross-check against VisualRadiometryToolkitCore" setup = [VRIoFixtures, RadiometricCameras] begin
    import VisualRadiometryToolkitIO
    import VisualGeometryToolkitCore as VgtkCore
    using VisualRadiometryToolkitCore: aperture_radius, world_ray
    using LinearAlgebra: norm

    python = get(ENV, "VRTK_MITSUBA_PYTHON", something(Sys.which("python3"), "python3"))
    variant = get(ENV, "VRTK_MITSUBA_VARIANT", "llvm_ad_rgb")
    probe = IOBuffer()
    has_mitsuba = try
        success(pipeline(`$python -c "import mitsuba, drjit; mitsuba.set_variant('$variant')"`; stdout = probe, stderr = probe))
    catch err
        print(probe, sprint(showerror, err))
        false
    end
    if !has_mitsuba
        why = "no Python with Mitsuba 3 and its variant $(variant) (tried $(python); set VRTK_MITSUBA_PYTHON): $(strip(String(take!(probe))))"
        # a gate that must run it (the cluster's) sets VRTK_MITSUBA_REQUIRED: there a missing Mitsuba is a failure
        haskey(ENV, "VRTK_MITSUBA_REQUIRED") && error("mitsuba sensor cross-check required but not run: " * why)
        @info "mitsuba sensor cross-check SKIPPED: " * why
        @test_skip "Mitsuba 3 is not installed"
    else
        script = joinpath(dirname(VisualRadiometryToolkitIO.mitsuba_sensor_plugin()), "crosscheck.py")
        # the samples: 13 × 11 film positions (inside the image, off the pixel grid) × 5 aperture samples (the centre too)
        film = [(Float32((i + 0.37) / 13), Float32((j + 0.61) / 11)) for i in 0:12 for j in 0:10]
        apert = [(0.5f0, 0.5f0), (0.1f0, 0.2f0), (0.93f0, 0.41f0), (0.27f0, 0.88f0), (0.66f0, 0.07f0)]
        pairs = [(f, a) for f in film for a in apert]
        # the pose (camera → world): a rotation about a tilted axis and a translation, as Mitsuba holds it (single precision)
        θ = 0.4; k = [0.3, -0.8, 0.52] ./ norm([0.3, -0.8, 0.52]); Kx = [0 -k[3] k[2]; k[3] 0 -k[1]; -k[2] k[1] 0]
        R = Float32.([1.0 0 0; 0 1 0; 0 0 1] + sin(θ) * Kx + (1 - cos(θ)) * Kx * Kx); t = Float32[0.3, -0.2, 1.7]
        T = vcat(hcat(R, t), Float32[0 0 0 1])
        pose = VgtkCore.EuclideanMap(SMatrix{3, 3, Float64}(R), SVector{3, Float64}(t); check = false)
        report = Dict{String, Any}("variant" => variant, "pairs" => length(pairs), "cameras" => Dict{String, Any}())
        mktempdir() do dir
            samples = joinpath(dir, "samples.json")
            write(samples, JSON.json((position = [collect(f) for (f, _) in pairs], aperture = [collect(a) for (_, a) in pairs],
                                      to_world = [collect(T[i, :]) for i in 1:4], scene_units_per_metre = 1.0)))
            for (name, c) in test_cameras()
                cam = joinpath(dir, "$(name).json"); out = joinpath(dir, "$(name)_rays.json")
                save(cam, c)
                run(`$python $script $cam $samples $out $variant`)
                r = JSON.parse(read(out, String))
                col(key, i) = [Float64(x) for x in r[key][i]]
                px, py = col("p", 1), col("p", 2); ax, ay = col("a_hat", 1), col("a_hat", 2)
                W, H = VgtkCore.extent(c.geometric)
                # the sensor position is the film sample's, scaled to the image (COLMAP pixels)
                @test px == [Float64(f[1]) * W for (f, _) in pairs] && py == [Float64(f[2]) * H for (f, _) in pairs]
                e = Dict("camera_direction" => 0.0, "camera_origin" => 0.0, "camera_weight_rel" => 0.0,
                         "world_origin" => 0.0, "world_direction" => 0.0, "world_weight_rel" => 0.0, "invalid" => 0)
                for i in eachindex(pairs)
                    𝐩 = SVector(px[i], py[i]); 𝐚 = aperture_radius(c) * SVector(ax[i], ay[i], 0.0)
                    d = VgtkCore.backproject(c, 𝐩, 𝐚)
                    V = Float64(c.vignetting(𝐩))
                    valid = all(isfinite, d)
                    @test r["valid"][i] == valid
                    valid || (e["invalid"] += 1; @test r["world_weight"][i] == 0; continue)
                    dm = SVector(r["camera_direction"][1][i], r["camera_direction"][2][i], r["camera_direction"][3][i])
                    am = SVector(r["camera_origin"][1][i], r["camera_origin"][2][i], r["camera_origin"][3][i])
                    e["camera_direction"] = max(e["camera_direction"], maximum(abs, dm - d))
                    e["camera_origin"] = max(e["camera_origin"], maximum(abs, am - 𝐚))
                    e["camera_weight_rel"] = max(e["camera_weight_rel"], abs(r["vignetting"][i] - V) / abs(V))
                    o, dw = world_ray(c, pose, 𝐩, 𝐚)
                    om = SVector(r["world_origin"][1][i], r["world_origin"][2][i], r["world_origin"][3][i])
                    dwm = SVector(r["world_direction"][1][i], r["world_direction"][2][i], r["world_direction"][3][i])
                    e["world_origin"] = max(e["world_origin"], maximum(abs, om - o))
                    e["world_direction"] = max(e["world_direction"], maximum(abs, dwm - dw))
                    e["world_weight_rel"] = max(e["world_weight_rel"], abs(r["world_weight"][i] - V) / abs(V))
                end
                @test e["camera_direction"] <= 1.0e-12
                @test e["camera_origin"] <= 1.0e-15
                @test e["camera_weight_rel"] <= 1.0e-12
                @test e["world_origin"] <= 1.0e-6 * (1 + norm(t))
                @test e["world_direction"] <= 1.0e-6
                @test e["world_weight_rel"] <= 1.0e-6
                startswith(name, "spline") && @test e["invalid"] > 0          # the absent node's windows are met, and agree
                report["cameras"][name] = e
                report["mitsuba"] = r["mitsuba"]; report["drjit"] = r["drjit"]
            end
        end
        @info "mitsuba sensor cross-check" report
        haskey(ENV, "VRTK_CROSSCHECK_REPORT") && write(ENV["VRTK_CROSSCHECK_REPORT"], JSON.json(report; pretty = 2))
    end
end
