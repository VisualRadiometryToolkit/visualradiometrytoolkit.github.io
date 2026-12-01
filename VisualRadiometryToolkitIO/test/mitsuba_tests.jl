# The Mitsuba 3 sensor (mitsuba/vrtk_sensor.py) against VisualRadiometryToolkitCore, ray by ray: the PERMANENT guard of the
# sensor's second implementation of the camera's evaluation (the owner's exception to the one-implementation rule,
# 2026-12-01). On a grid of film samples × aperture samples of each test camera (spline lenses, one with an absent node and
# one whose calibrated area leaves the image's border to the lattice's continuation; pinholes, one with skew and one with a
# lens coverage; every vignetting field — a tensor-product box the image leaves, a radial profile the image's corners
# exceed, log fields of both — and none; a focus surface that varies), the sensor's rays and weights are compared with
# VisualRadiometryToolkitCore's `backproject(camera, 𝐩, 𝐚)`, `world_ray` and the vignetting at the SAME sensor position 𝐩
# and unit-disc point â (the ones the sensor evaluated, read back in double precision):
#
#   camera frame (double precision, both sides):  direction ≤ 1e-12, aperture point ≤ 1e-15 m, weight ≤ 1e-12 relative,
#                                                 the same rays imaged (an absent spline node: NaN here, invalid there)
#   world ray (Mitsuba's single-precision ray):   origin ≤ 1e-6 (1 + |t|), direction ≤ 1e-6, weight ≤ 1e-6 relative
#
# Every camera is checked with a rigid pose and the scene in metres (the world ray is `world_ray`'s); two more runs take a
# film crop, a pose with a uniform scale and a scene in millimetres (scene_units_per_metre 1000: the world ray is the
# pose's matrix applied to 1000·𝐚 and to the direction, normalised).
#
# The items run where a Python with Mitsuba 3 is found (VRTK_MITSUBA_PYTHON, else `python3`) and are skipped, saying why,
# where none is (a gate that sets VRTK_MITSUBA_REQUIRED fails instead). VRTK_MITSUBA_VARIANT picks the variant (default
# llvm_ad_rgb; the GPU gate runs cuda_ad_rgb); VRTK_CROSSCHECK_REPORT names a file the measured errors are written to.

@testitem "mitsuba sensor: per-pixel cross-check against VisualRadiometryToolkitCore" setup = [VRIoFixtures, RadiometricCameras, MitsubaRunner] begin
    import VisualGeometryToolkitCore as VgtkCore
    using VisualRadiometryToolkitCore: aperture_radius, world_ray
    using LinearAlgebra: norm, normalize

    python, variant, why = mitsuba_python()
    if why !== nothing
        @info "mitsuba sensor cross-check SKIPPED: " * why
        @test_skip "Mitsuba 3 is not installed"
    else
        script = mitsuba_script("crosscheck.py")
        # the samples: 13 × 11 film positions (inside the film, off the pixel grid) × 5 aperture samples (the centre too)
        film = [(Float32((i + 0.37) / 13), Float32((j + 0.61) / 11)) for i in 0:12 for j in 0:10]
        apert = [(0.5f0, 0.5f0), (0.1f0, 0.2f0), (0.93f0, 0.41f0), (0.27f0, 0.88f0), (0.66f0, 0.07f0)]
        pairs = [(f, a) for f in film for a in apert]
        # the rigid pose (camera → world, single precision as Mitsuba holds it): a rotation about a tilted axis, a translation
        θ = 0.4; k = [0.3, -0.8, 0.52] ./ norm([0.3, -0.8, 0.52]); Kx = [0 -k[3] k[2]; k[3] 0 -k[1]; -k[2] k[1] 0]
        R = Float32.([1.0 0 0; 0 1 0; 0 0 1] + sin(θ) * Kx + (1 - cos(θ)) * Kx * Kx); t = Float32[0.3, -0.2, 1.7]
        rigid = (M = R, t = t, scale = 1.0, crop = nothing)
        scaled = (M = Float32.(2.0 * R), t = Float32[300.0, -200.0, 1700.0], scale = 1000.0, crop = [10, 7, 40, 30])
        cameras = test_cameras()
        runs = vcat([(name, c, rigid) for (name, c) in cameras],
                    [("$(name)_crop_scaled_mm", c, scaled) for (name, c) in cameras if name in ("spline_log_projective", "pinhole_skew_radial_beyond")])
        report = Dict{String, Any}("variant" => variant, "pairs" => length(pairs), "runs" => Dict{String, Any}())
        mktempdir() do dir
            for (name, c, P) in runs
                cam = joinpath(dir, "$(name).json"); samples = joinpath(dir, "$(name)_samples.json"); out = joinpath(dir, "$(name)_rays.json")
                save(cam, c)
                T = vcat(hcat(P.M, P.t), Float32[0 0 0 1])
                write(samples, JSON.json((position = [collect(f) for (f, _) in pairs], aperture = [collect(a) for (_, a) in pairs],
                                          to_world = [collect(T[i, :]) for i in 1:4], scene_units_per_metre = P.scale, crop = P.crop)))
                run(`$python $script $cam $samples $out $variant`)
                r = JSON.parse(read(out, String))
                col(key, i) = [Float64(x) for x in r[key][i]]
                px, py = col("p", 1), col("p", 2); ax, ay = col("a_hat", 1), col("a_hat", 2)
                W, H = VgtkCore.extent(c.geometric)
                ox, oy, cw, ch = P.crop === nothing ? (0, 0, W, H) : P.crop
                # the sensor position is the film sample's, scaled to the film's crop window (COLMAP pixels)
                @test px == [ox + Float64(f[1]) * cw for (f, _) in pairs] && py == [oy + Float64(f[2]) * ch for (f, _) in pairs]
                M = Float64.(P.M); tt = Float64.(P.t)
                pose = VgtkCore.EuclideanMap(SMatrix{3, 3, Float64}(M), SVector{3, Float64}(tt); check = false)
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
                    # the world ray: `world_ray` for the rigid pose in metres; else the pose's matrix on the scaled ray
                    o, dw = P.scale == 1 && P.crop === nothing ? world_ray(c, pose, 𝐩, 𝐚) :
                            (SMatrix{3, 3}(M) * (P.scale * 𝐚) + SVector{3}(tt), normalize(SMatrix{3, 3}(M) * d))
                    om = SVector(r["world_origin"][1][i], r["world_origin"][2][i], r["world_origin"][3][i])
                    dwm = SVector(r["world_direction"][1][i], r["world_direction"][2][i], r["world_direction"][3][i])
                    e["world_origin"] = max(e["world_origin"], maximum(abs, om - o))
                    e["world_direction"] = max(e["world_direction"], maximum(abs, dwm - dw))
                    e["world_weight_rel"] = max(e["world_weight_rel"], abs(r["world_weight"][i] - V) / abs(V))
                end
                @test e["camera_direction"] <= 1.0e-12
                @test e["camera_origin"] <= 1.0e-15
                @test e["camera_weight_rel"] <= 1.0e-12
                @test e["world_origin"] <= 1.0e-6 * (1 + norm(tt))
                @test e["world_direction"] <= 1.0e-6
                @test e["world_weight_rel"] <= 1.0e-6
                if name in ("spline_log_projective", "spline_radial")
                    @test e["invalid"] > 0          # the absent node's windows are met, and agree
                end
                report["runs"][name] = e
                report["mitsuba"] = r["mitsuba"]; report["drjit"] = r["drjit"]
            end
        end
        @info "mitsuba sensor cross-check" report
        haskey(ENV, "VRTK_CROSSCHECK_REPORT") && write(ENV["VRTK_CROSSCHECK_REPORT"], JSON.json(report; pretty = 2))
    end
end

@testitem "mitsuba sensor: its refusals, parameter updates, gradients and an integrator's render" setup = [VRIoFixtures, RadiometricCameras, MitsubaRunner] begin
    using VisualRadiometryToolkitCore: RadiometricCameraModel, Focus, NoVignetting
    # mitsuba/selftest.py: the sensor's refusals (a filter that is not the box, a sampled border, hand-edited records), a
    # relative file name through Mitsuba's file resolver, `mi.traverse` + `params.update()` reaching the rays, gradients
    # through `sample_ray` against finite differences, an integrator's render that honours the aperture sample (defocus)
    # and its gradients (see the script's header). It reads the cameras written here.
    python, variant, why = mitsuba_python()
    if why !== nothing
        @info "mitsuba sensor selftest SKIPPED: " * why
        @test_skip "Mitsuba 3 is not installed"
    else
        mktempdir() do dir
            for (name, c) in test_cameras()
                save(joinpath(dir, "$(name).json"), c)
            end
            # the defocus pair: a pinhole focused at 2 m, a 15 cm aperture (a plane at 0.7 m blurred over a checker square)
            # and a 1 μm one (a pinhole's image)
            pin = pinhole_camera()
            save(joinpath(dir, "defocus_wide.json"), RadiometricCameraModel(pin, Focus(pin, 2.0), 0.15, NoVignetting()))
            save(joinpath(dir, "defocus_pinhole.json"), RadiometricCameraModel(pin, Focus(pin, 2.0), 1.0e-6, NoVignetting()))
            out = IOBuffer()
            ok = success(pipeline(`$python $(mitsuba_script("selftest.py")) $dir $variant`; stdout = out, stderr = out))
            log = String(take!(out))
            @info "mitsuba sensor selftest" log
            @test ok
            @test occursin("selftest: every check holds", log)
        end
    end
end
