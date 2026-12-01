# =============================================================================
# RadiometricCameras — the test cameras of the radiometric camera's record and of the Mitsuba sensor's cross-check
# =============================================================================
#
# Pulled into an item by `setup = [RadiometricCameras]`: `test_cameras()` (name => camera), every lens the record holds
# (a spline lens with an absent node, a pinhole), every vignetting field and none, a focus surface that varies.

@testsetup module RadiometricCameras
    using StaticArrays: SVector, SMatrix
    import VisualGeometryToolkitCore as VgtkCore
    using VisualRadiometryToolkitCore: RadiometricCameraModel, Focus, FocusSpline, TensorProductVignetting, RadialVignetting,
        LogVignetting, NoVignetting, ProjectiveChart, with_control_points

    export spline_camera, pinhole_camera, test_cameras

    const W, H = 64, 48

    # A spline-lens camera (VisualGeometryToolkitCore's SplineLens) of a W × H image: a 12 × 9 lattice of direction controls of a
    # distorted, slightly irregular field (not unit, as a fit's controls), the node (1, 1) absent, so the windows that read it
    # image nothing.
    # `calib_area`: the calibrated pixel area the lattice is laid over (the whole image by default; a smaller one leaves the
    # image's border to the lattice's continuation, as a real calibration whose corners lie outside its area).
    function spline_camera(; calib_area = VgtkCore.Rect(0, 0, W, H))
        gw, gh = 12, 9
        C = [begin
                 x = 0.9 * (j - 6.5) / 5; y = 0.7 * (i - 5) / 4; r2 = x^2 + y^2
                 SVector(x * (1 + 0.08r2) + 0.01sin(3i), y * (1 + 0.05r2) + 0.01cos(2j), 1.0 - 0.05r2)
             end for i in 1:gh, j in 1:gw]
        model = VgtkCore.CameraModel(VgtkCore.SplineLens, C, VgtkCore.Size2(W, H); calib_area)
        present = trues(gh, gw); present[1, 1] = false
        return VgtkCore.BoundedCamera(VgtkCore.with_present(model, present), VgtkCore.Size2(W, H))
    end

    # A pinhole camera (VisualGeometryToolkitCore's Lens(Perspective())) of a W × H image; `skew` its K's skew, `lens_coverage`
    # the bounded camera's (not read by a back-projection).
    pinhole_camera(; skew = 0.0, lens_coverage = nothing) = VgtkCore.BoundedCamera(
        VgtkCore.CameraModel(VgtkCore.LogicalIntrinsics(VgtkCore.CameraCalibrationMat(SMatrix{3, 3}(52.5, 0, 0, skew, 51.75, 0, 32.3, 23.9, 1))),
                             VgtkCore.Lens(VgtkCore.Perspective())),
        VgtkCore.Size2(W, H); lens_coverage)

    # A focus surface on a 3 × 3 grid of the image whose nodal values vary (focused between 1.2 and 1.9 m).
    tilted_focus() = Focus(FocusSpline(VgtkCore.grid_nodes(3, VgtkCore.Rect(0, 0, W, H))), [1 / (1.5 + 0.2sin(1.3k)) for k in 1:9])

    # The test cameras: every lens the record holds, every vignetting field and none.
    function test_cameras()
        tp = with_control_points(TensorProductVignetting((5, 4), VgtkCore.Rect(0.0, 0.0, W, H); degree = (2, 3)),
                                 [0.8 + 0.031i - 0.017j + 0.004i * j for i in 1:5, j in 1:4])
        rl = with_control_points(RadialVignetting(7, SVector(31.7, 24.2), 40.5), [1.0, 1.0, 0.97, 0.93, 0.86, 0.8, 0.71])
        rp = with_control_points(RadialVignetting(9, SVector(33.1, 22.6), 30.0; chart = ProjectiveChart()), [0.0, 0.0, -0.02, -0.05, -0.1, -0.16, -0.22, -0.3, -0.4])
        # fields whose arguments leave their knots: a tensor-product box inside the image (clamped outside), a radial profile
        # whose radius the image's corners exceed (ρ > 1); a log field of a tensor-product surface
        tp_box = with_control_points(TensorProductVignetting((4, 4), VgtkCore.Rect(10.0, 8.0, 40.0, 30.0); degree = 2),
                                     [0.7 + 0.05i + 0.03j for i in 1:4, j in 1:4])
        rl_short = with_control_points(RadialVignetting(6, SVector(30.5, 25.5), 20.0), [1.0, 1.0, 0.95, 0.85, 0.7, 0.55])
        log_tp = LogVignetting(with_control_points(TensorProductVignetting((4, 3), VgtkCore.Rect(0.0, 0.0, W, H); degree = (3, 2)),
                                                   [-0.01i * j for i in 1:4, j in 1:3]))
        return [
            "spline_log_projective" => RadiometricCameraModel(spline_camera(), tilted_focus(), 0.0021, LogVignetting(rp)),
            "spline_radial" => RadiometricCameraModel(spline_camera(), Focus(spline_camera(), 0.8), 0.004, rl),
            "spline_calib_area_tp_box" => RadiometricCameraModel(spline_camera(; calib_area = VgtkCore.Rect(8, 6, 48, 36)), tilted_focus(), 0.003, tp_box),
            "pinhole_tensor_product" => RadiometricCameraModel(pinhole_camera(), tilted_focus(), 0.0035, tp),
            "pinhole_none" => RadiometricCameraModel(pinhole_camera(), tilted_focus(), 0.0015, NoVignetting()),
            "pinhole_skew_radial_beyond" => RadiometricCameraModel(pinhole_camera(; skew = 0.7), tilted_focus(), 0.0025, rl_short),
            "pinhole_coverage_log_tp" => RadiometricCameraModel(pinhole_camera(; lens_coverage = VgtkCore.Rect2{Float64}(2.0, 2.0, 60.0, 44.0)),
                                                                tilted_focus(), 0.002, log_tp),
        ]
    end
end

# =============================================================================
# MitsubaRunner — the Python with Mitsuba 3 the sensor's items run (or why there is none)
# =============================================================================
#
# `mitsuba_python()` is `(python, variant, nothing)` when VRTK_MITSUBA_PYTHON (else `python3`) imports Mitsuba 3 and sets
# the variant VRTK_MITSUBA_VARIANT (default llvm_ad_rgb), else `(python, variant, why)`. An item skips, saying why, unless
# VRTK_MITSUBA_REQUIRED is set (a gate that must run it), where a missing Mitsuba is an error.

@testsetup module MitsubaRunner
    import VisualRadiometryToolkitIO
    export mitsuba_python, mitsuba_script

    function mitsuba_python()
        python = get(ENV, "VRTK_MITSUBA_PYTHON", something(Sys.which("python3"), "python3"))
        variant = get(ENV, "VRTK_MITSUBA_VARIANT", "llvm_ad_rgb")
        probe = IOBuffer()
        ok = try
            success(pipeline(`$python -c "import mitsuba, drjit; mitsuba.set_variant('$variant')"`; stdout = probe, stderr = probe))
        catch err
            print(probe, sprint(showerror, err))
            false
        end
        ok && return (python, variant, nothing)
        why = "no Python with Mitsuba 3 and its variant $(variant) (tried $(python); set VRTK_MITSUBA_PYTHON): $(strip(String(take!(probe))))"
        haskey(ENV, "VRTK_MITSUBA_REQUIRED") && error("the Mitsuba sensor's items are required but cannot run: " * why)
        return (python, variant, why)
    end

    # a script shipped beside the sensor (mitsuba/)
    mitsuba_script(name) = joinpath(dirname(VisualRadiometryToolkitIO.mitsuba_sensor_plugin()), name)
end
