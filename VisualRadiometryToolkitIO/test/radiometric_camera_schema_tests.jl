# vrtk/radiometric_camera/v1.0: a RadiometricCameraModel's model parameters written and read back (a spline-lens camera, a
# pinhole; each vignetting field, and none), byte for byte on a second write; the record's shape; the reader's refusals.

@testitem "radiometric camera: written and read back, byte for byte on a second write" setup = [VRIoFixtures, RadiometricCameras] begin
    using VisualRadiometryToolkitCore: RadiometricCameraModel, NoVignetting, BroadbandSensitivity, geometric, focus, aperture_radius
    import VisualGeometryToolkitCore as VgtkCore
    mktempdir() do dir
        for (name, c) in test_cameras()
            p = joinpath(dir, "$(name).json")
            save(p, c; provenance = (source = name,))
            b = load(RadiometricCameraModel, p)
            @test b isa RadiometricCameraModel && b.spectral_sensitivity === BroadbandSensitivity()
            # every part as it was: the geometric camera (its K and lens, bit for bit), the focus surface (its nodes, values and the
            # spline's coefficients, rebuilt from them), the aperture radius, the vignetting
            @test VgtkCore.extent(geometric(b)) == VgtkCore.extent(geometric(c)) && VgtkCore.model(geometric(b)).intrinsics.K == VgtkCore.model(geometric(c)).intrinsics.K
            us = [SVector(0.5 + 7.3i, 0.25 + 5.1j) for i in 0:8 for j in 0:8]
            @test isequal([VgtkCore.backproject(geometric(b), u) for u in us], [VgtkCore.backproject(geometric(c), u) for u in us])
            @test focus(b).nodes == focus(c).nodes && focus(b).t̂_i == focus(c).t̂_i && focus(b).w == focus(c).w && focus(b).a == focus(c).a
            @test aperture_radius(b) == aperture_radius(c)
            @test b.vignetting == c.vignetting
            # what is read writes back byte for byte
            q = joinpath(dir, "again.json")
            save(q, b; provenance = (source = name,))
            @test read(q) == read(p)
            d = JSON.parse(read(p, String))
            @test d["schema"] == "vrtk/radiometric_camera/v1.0" && d["units"]["pixel"] == "colmap" && d["units"]["length"] == "mm"
            @test collect(keys(d))[5:end] == vcat(["camera", "aperture", "focus"], c.vignetting === NoVignetting() ? String[] : ["vignetting"],
                                                  ["spectral_sensitivity", "provenance"])
            @test d["aperture"]["radius"] == aperture_radius(c) * 1000                     # in units.length
            @test d["spectral_sensitivity"] == Dict("type" => "broadband")
            @test d["focus"]["unit"] == "1/m" && length(d["focus"]["system"]) == length(d["focus"]["nodes"]) + 3
        end
        # the lengths in another unit read back the same
        c = last(first(test_cameras()))
        save(joinpath(dir, "m.json"), c; length_unit = m)
        @test aperture_radius(load(RadiometricCameraModel, joinpath(dir, "m.json"))) == aperture_radius(c)
    end
end

@testitem "radiometric camera: the record's refusals" setup = [VRIoFixtures, RadiometricCameras] begin
    using VisualRadiometryToolkitCore: RadiometricCameraModel, Focus
    import VisualGeometryToolkitCore as VgtkCore
    mktempdir() do dir
        c = last(first(test_cameras()))
        p = joinpath(dir, "c.json")
        save(p, c)
        edited(f) = VgtkIO.edited_copy(f, p)
        # a `system` that is not the nodes' spline system
        @test_throws r"system.*not the spline system of its nodes" load(RadiometricCameraModel, edited(t -> t["focus"]["system"][2][3] *= 1.001))
        @test_throws ArgumentError load(RadiometricCameraModel, edited(t -> pop!(t["focus"]["system"])))
        @test_throws ArgumentError load(RadiometricCameraModel, edited(t -> pop!(t["focus"]["parameters"])))
        @test_throws ArgumentError load(RadiometricCameraModel, edited(t -> t["focus"]["unit"] = "1/mm"))
        @test_throws ArgumentError load(RadiometricCameraModel, edited(t -> t["spectral_sensitivity"]["type"] = "other"))
        @test_throws ArgumentError load(RadiometricCameraModel, edited(t -> delete!(t, "spectral_sensitivity")))
        @test_throws ArgumentError load(RadiometricCameraModel, edited(t -> delete!(t["aperture"], "radius")))
        # a geometric camera that is not bounded by its image has no record
        bare = RadiometricCameraModel(VgtkCore.model(c.geometric), c.focus, c.aperture_radius, c.vignetting)
        @test_throws r"BoundedCamera" save(joinpath(dir, "bare.json"), bare)
        @test !isfile(joinpath(dir, "bare.json"))
        # a calibration manifest lists the file, and reading it checks the file by this package's table
        VgtkIO.save_manifest(dir, ["c.json"]; result_kind = "image")
        @test length(VgtkIO.load_manifest(dir).files) == 1
    end
end

@testitem "radiometric camera: the body embeds in a kind of another package" setup = [VRIoFixtures, RadiometricCameras] begin
    import VisualRadiometryToolkitIO
    using VisualRadiometryToolkitCore: RadiometricCameraModel
    HOLDER = VgtkIO.KindSpec("toy/holder/v1.0", [:camera => VisualRadiometryToolkitIO.RADIOMETRIC_CAMERA_BODY]; package = "Toy")
    c = last(test_cameras()[3])
    mktempdir() do dir
        path = joinpath(dir, "holder.json")
        style = VgtkIO.VgioStyle(; length_unit = m, pixel_frame = PixelFrame{:opencv})
        VgtkIO.write_kind(path, HOLDER, (camera = c,); style)
        r = VgtkIO.read_kind(path, HOLDER)
        @test r.camera.focus.nodes[1] == [-0.5, -0.5]          # the nodes in the file's pixel frame
        b = JSON.lift(VgtkIO.VgioStyle(r), RadiometricCameraModel, r.camera)
        @test b.focus.nodes == c.focus.nodes && b.focus.t̂_i == c.focus.t̂_i && b.vignetting == c.vignetting && b.aperture_radius == c.aperture_radius
    end
end

@testitem "radiometric camera: the focus system is checked row by row and in what it evaluates (a 4256 × 2848 camera)" setup = [VRIoFixtures] begin
    using VisualRadiometryToolkitCore: RadiometricCameraModel, Focus, FocusSpline, NoVignetting, n_nodes
    import VisualGeometryToolkitCore as VgtkCore
    W, H = 4256, 2848
    g = VgtkCore.BoundedCamera(VgtkCore.CameraModel(VgtkCore.LogicalIntrinsics(VgtkCore.CameraCalibrationMat(
            SMatrix{3, 3}(1744.0, 0, 0, 0, 1744.0, 0, 2128.3, 1424.1, 1))), VgtkCore.Lens(VgtkCore.Perspective())), VgtkCore.Size2(W, H))
    f = Focus(FocusSpline(VgtkCore.grid_nodes(5, VgtkCore.Rect(0, 0, W, H))), [1 / (0.3 + 0.02sin(0.7k)) for k in 1:25])
    c = RadiometricCameraModel(g, f, 0.00086, NoVignetting())
    mktempdir() do dir
        p = joinpath(dir, "c.json")
        save(p, c)
        @test load(RadiometricCameraModel, p).focus.w == f.w
        edited(e) = VgtkIO.edited_copy(e, p)
        N = n_nodes(f)
        # a weight's row (σ²-scaled: far below the affine rows, which a check of the whole matrix would let it hide under)
        # and an affine row, each with its largest entry off by 1e-6 of itself: refused, naming the row
        bump(row) = (k = argmax(abs.(row)); row[k] *= 1 + 1.0e-6)
        @test_throws r"row 2 of the focus surface's `system`" load(RadiometricCameraModel, edited(t -> bump(t["focus"]["system"][2])))
        @test_throws r"row 27 of the focus surface's `system`" load(RadiometricCameraModel, edited(t -> bump(t["focus"]["system"][N + 2])))
        # an entry a rounding off (a system solved on another machine): read
        @test load(RadiometricCameraModel, edited(t -> t["focus"]["system"][2][5] = nextfloat(t["focus"]["system"][2][5]))) isa RadiometricCameraModel
    end
end

@testitem "radiometric camera: only what a reader rebuilds is exported (double precision, a radial profile on its chart's knots); a vrtk record of another kind is refused" setup = [VRIoFixtures, RadiometricCameras] begin
    using VisualRadiometryToolkitCore: RadiometricCameraModel, RadialVignetting, ProjectiveChart, with_focus, with_vignetting,
        projective_knots
    import VisualGeometryToolkitCore as VgtkCore
    c = last(test_cameras()[2])                    # spline_radial
    mktempdir() do dir
        # a camera in single precision (a device copy) is not the model: refused, naming the part
        @test_throws r"focus surface is Float32" save(joinpath(dir, "f32.json"), with_focus(c, VgtkCore.convert_eltype(Float32, c.focus)))
        # a radial profile on knots other than its chart's rule would read back as another field: refused
        P = collect(range(1.0, 0.6; length = 7))
        odd = RadialVignetting([0, 0, 0, 0, 0.3, 0.45, 0.8, 1, 1, 1, 1.0], SVector(31.7, 24.2), 40.5, P; degree = 3)
        @test_throws r"knots are not its chart's rule" save(joinpath(dir, "odd.json"), with_vignetting(c, odd))
        rule = RadialVignetting(VgtkCore.clamped_knots(7, 3, 0.0, 1.0), SVector(31.7, 24.2), 40.5, P; degree = 3)
        save(joinpath(dir, "rule.json"), with_vignetting(c, rule))
        @test load(RadiometricCameraModel, joinpath(dir, "rule.json")).vignetting == rule
        proj = RadialVignetting(projective_knots(9, 3), SVector(31.7, 24.2), 30.0, collect(range(0.0, -0.4; length = 9)); degree = 3, chart = ProjectiveChart())
        save(joinpath(dir, "proj.json"), with_vignetting(c, proj))
        @test load(RadiometricCameraModel, joinpath(dir, "proj.json")).vignetting == proj
        # the owner `vrtk`'s record check reads a radiometric camera, and refuses any other vrtk kind by its schema
        @test VgtkIO.validate_record(Val(:vrtk), joinpath(dir, "rule.json"), "vrtk/radiometric_camera/v1.0") === nothing
        @test_throws r"not a kind of VisualRadiometryToolkitIO" VgtkIO.validate_record(Val(:vrtk), joinpath(dir, "rule.json"), "vrtk/light_rig/v1.0")
    end
end

@testitem "radiometric camera: a non-central geometric camera saves and loads; its single-precision copy is refused" setup = [VRIoFixtures, RadiometricCameras] begin
    using VisualRadiometryToolkitCore: RadiometricCameraModel
    import VisualGeometryToolkitCore as VgtkCore
    # the double-precision check asks every camera model, not only a central CameraModel: a NoncentralSplineModel (a body
    # with a `type`, which VisualGeometryToolkitIO writes and the Mitsuba sensor refuses by name) is the record's camera
    c = last(test_cameras()[1])                    # spline_log_projective
    g = c.geometric
    m = VgtkCore.model(g)
    d = m.lens.backward
    nc = VgtkCore.NoncentralSplineModel(m.intrinsics, d, VgtkCore.ChartSpline(d.area, fill(SVector(1.0e-3, -2.0e-3, 0.0), size(d.controls)));
                                        present = m.lens.present)
    cn = RadiometricCameraModel(VgtkCore.BoundedCamera(nc, VgtkCore.extent(g)), c.focus, c.aperture_radius, c.vignetting)
    mktempdir() do dir
        save(joinpath(dir, "nc.json"), cn)
        r = load(RadiometricCameraModel, joinpath(dir, "nc.json"))
        rm = VgtkCore.model(r.geometric)
        @test rm isa VgtkCore.NoncentralSplineModel
        held = m.lens.present                       # the held nodes (the file holds no other)
        @test rm.present == held && rm.directions.controls[held] == nc.directions.controls[held] && rm.points.controls[held] == nc.points.controls[held]
        @test r.focus.t̂_i == c.focus.t̂_i && r.vignetting == c.vignetting && r.aperture_radius == c.aperture_radius
        n32 = RadiometricCameraModel(VgtkCore.BoundedCamera(VgtkCore.convert_eltype(Float32, nc), VgtkCore.extent(g)), c.focus, c.aperture_radius, c.vignetting)
        @test_throws r"the geometric camera is .*Float32" save(joinpath(dir, "nc32.json"), n32)
        c32 = RadiometricCameraModel(VgtkCore.convert_eltype(Float32, g), c.focus, c.aperture_radius, c.vignetting)
        @test_throws r"the geometric camera is .*Float32" save(joinpath(dir, "c32.json"), c32)
    end
end
