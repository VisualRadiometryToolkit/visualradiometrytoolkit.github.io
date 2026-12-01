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
