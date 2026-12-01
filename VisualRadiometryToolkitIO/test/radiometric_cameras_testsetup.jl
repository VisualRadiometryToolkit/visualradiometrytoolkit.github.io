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
    function spline_camera()
        gw, gh = 12, 9
        C = [begin
                 x = 0.9 * (j - 6.5) / 5; y = 0.7 * (i - 5) / 4; r2 = x^2 + y^2
                 SVector(x * (1 + 0.08r2) + 0.01sin(3i), y * (1 + 0.05r2) + 0.01cos(2j), 1.0 - 0.05r2)
             end for i in 1:gh, j in 1:gw]
        model = VgtkCore.CameraModel(VgtkCore.SplineLens, C, VgtkCore.Size2(W, H))
        present = trues(gh, gw); present[1, 1] = false
        return VgtkCore.BoundedCamera(VgtkCore.with_present(model, present), VgtkCore.Size2(W, H))
    end

    # A pinhole camera (VisualGeometryToolkitCore's Lens(Perspective())) of a W × H image.
    pinhole_camera() = VgtkCore.BoundedCamera(
        VgtkCore.CameraModel(VgtkCore.LogicalIntrinsics(VgtkCore.CameraCalibrationMat(SMatrix{3, 3}(52.5, 0, 0, 0, 51.75, 0, 32.3, 23.9, 1))),
                             VgtkCore.Lens(VgtkCore.Perspective())),
        VgtkCore.Size2(W, H))

    # A focus surface on a 3 × 3 grid of the image whose nodal values vary (focused between 1.2 and 1.9 m).
    tilted_focus() = Focus(FocusSpline(VgtkCore.grid_nodes(3, VgtkCore.Rect(0, 0, W, H))), [1 / (1.5 + 0.2sin(1.3k)) for k in 1:9])

    # The test cameras: every lens the record holds, every vignetting field and none.
    function test_cameras()
        tp = with_control_points(TensorProductVignetting((5, 4), VgtkCore.Rect(0.0, 0.0, W, H); degree = (2, 3)),
                                 [0.8 + 0.031i - 0.017j + 0.004i * j for i in 1:5, j in 1:4])
        rl = with_control_points(RadialVignetting(7, SVector(31.7, 24.2), 40.5), [1.0, 1.0, 0.97, 0.93, 0.86, 0.8, 0.71])
        rp = with_control_points(RadialVignetting(9, SVector(33.1, 22.6), 30.0; chart = ProjectiveChart()), [0.0, 0.0, -0.02, -0.05, -0.1, -0.16, -0.22, -0.3, -0.4])
        return [
            "spline_log_projective" => RadiometricCameraModel(spline_camera(), tilted_focus(), 0.0021, LogVignetting(rp)),
            "spline_radial" => RadiometricCameraModel(spline_camera(), Focus(spline_camera(), 0.8), 0.004, rl),
            "pinhole_tensor_product" => RadiometricCameraModel(pinhole_camera(), tilted_focus(), 0.0035, tp),
            "pinhole_none" => RadiometricCameraModel(pinhole_camera(), tilted_focus(), 0.0015, NoVignetting()),
        ]
    end
end
