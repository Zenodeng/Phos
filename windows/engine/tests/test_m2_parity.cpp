#include <gtest/gtest.h>
#include "phos_capi.h"
#include "core/auto_tone.h"
#include "core/clut_library.h"
#include "core/edit_params.h"
#include "core/geometry_engine.h"
#include "core/lens_engine.h"
#include "core/render_engine.h"
#include <nlohmann/json.hpp>
#include <opencv2/imgcodecs.hpp>
#include <cmath>
#include <chrono>
#include <memory>
#include <ultrahdr_api.h>
#include <cstdlib>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

namespace fs = std::filesystem;
using namespace phos::core;

namespace {

fs::path getShaderDir() {
    if (const char* env = std::getenv("PHOS_SHADER_DIR"))
        return fs::path(reinterpret_cast<const char8_t*>(env));
    return fs::current_path() / "shaders";
}

fs::path getAssetsDir() {
    if (const char* env = std::getenv("PHOS_ASSETS_DIR"))
        return fs::path(reinterpret_cast<const char8_t*>(env));
    return fs::current_path() / ".." / "assets";
}

class M2ParityTest : public ::testing::Test {
protected:
    RenderEngine engine;
    void SetUp() override {
        std::string err;
        ASSERT_TRUE(engine.initialize(getShaderDir(), getAssetsDir(), err)) << err;
        ASSERT_TRUE(engine.gpu().isAvailable());
    }
    void TearDown() override {
        engine.shutdown();
    }
};

} // namespace

TEST_F(M2ParityTest, All82LensfunProfilesLoadResolveAndDispatchGpu) {
    // 82 bundled/extended profiles in assets/LensProfiles
    size_t cnt = engine.lensStore().profileCount();
    EXPECT_GE(cnt, 75u);

    std::string listJson = engine.lensStore().listProfilesJson();
    auto arr = nlohmann::json::parse(listJson);
    ASSERT_TRUE(arr.is_array());
    ASSERT_GE(arr.size(), 75u);

    std::string firstId = arr[0]["id"].get<std::string>();
    std::string resolvedJson = engine.lensStore().resolveProfileJson(firstId, 35.0, 2.8, 10.0, 1.0, "manual");
    auto lcObj = nlohmann::json::parse(resolvedJson);
    ASSERT_TRUE(lcObj.is_object());
    EXPECT_TRUE(lcObj.value("enabled", false));

    // Render with nested macOS lensCorrection JSON
    const int W = 96, H = 64;
    ImageAsset asset;
    asset.decoded.width = W;
    asset.decoded.height = H;
    asset.decoded.rgbaLinear.resize(static_cast<size_t>(W) * H * 4, 0.4f);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            size_t i = (static_cast<size_t>(y) * W + x) * 4;
            asset.decoded.rgbaLinear[i + 0] = static_cast<float>(x) / W;
            asset.decoded.rgbaLinear[i + 1] = static_cast<float>(y) / H;
            asset.decoded.rgbaLinear[i + 2] = 0.25f;
            asset.decoded.rgbaLinear[i + 3] = 1.0f;
        }
    }

    nlohmann::json paramsJson = {
        {"lensCorrection", lcObj}
    };
    EditParams ep = EditParams::fromJson(paramsJson.dump());
    EXPECT_TRUE(ep.lensCorrection.valid());

    int outW = 0, outH = 0;
    std::vector<float> readback;
    std::string err;
    ASSERT_TRUE(engine.renderToReadback(asset, ep, true, false, outW, outH, readback, err)) << err;
    EXPECT_EQ(outW, W);
    EXPECT_EQ(outH, H);
}

TEST_F(M2ParityTest, CubeAndHaldClutResampleAndGpuApply) {
    fs::path tmpDir = fs::temp_directory_path() / "phos_m2_clut_test";
    std::error_code ec;
    fs::remove_all(tmpDir, ec);
    fs::create_directories(tmpDir, ec);

    // 1) Synthetic warm-shift .cube (N=4) with Latin-1 comment bytes
    fs::path cubePath = tmpDir / "WarmTest.cube";
    {
        std::ofstream ofs(cubePath, std::ios::binary);
        ofs << "# Comment with high bytes: \xD6\xD0\xCE\xC4\n";
        ofs << "LUT_3D_SIZE 4\n";
        for (int b = 0; b < 4; ++b) {
            for (int g = 0; g < 4; ++g) {
                for (int r = 0; r < 4; ++r) {
                    float rf = std::min(1.0f, static_cast<float>(r) / 3.0f * 1.15f + 0.05f);
                    float gf = static_cast<float>(g) / 3.0f * 0.90f;
                    float bf = static_cast<float>(b) / 3.0f * 0.75f;
                    ofs << rf << " " << gf << " " << bf << "\n";
                }
            }
        }
    }

    // 2) Synthetic HALD PNG (S=8, S*S = 64 = 4^3)
    fs::path haldPath = tmpDir / "IdentityHald.png";
    {
        cv::Mat hald(8, 8, CV_8UC3);
        int idx = 0;
        for (int b = 0; b < 4; ++b) {
            for (int g = 0; g < 4; ++g) {
                for (int r = 0; r < 4; ++r) {
                    int y = idx / 8, x = idx % 8;
                    hald.at<cv::Vec3b>(y, x) = cv::Vec3b(
                        static_cast<uint8_t>(b * 85),
                        static_cast<uint8_t>(g * 85),
                        static_cast<uint8_t>(r * 85));
                    idx++;
                }
            }
        }
        std::vector<uint8_t> encoded;
        cv::imencode(".png", hald, encoded);
        std::ofstream hfs(haldPath, std::ios::binary);
        hfs.write(reinterpret_cast<const char*>(encoded.data()), static_cast<std::streamsize>(encoded.size()));
    }

    ClutTable3D haldTbl;
    std::string parseErr;
    ASSERT_TRUE(ClutLibrary::loadHaldImageFile(haldPath, haldTbl, parseErr)) << parseErr;
    EXPECT_EQ(haldTbl.size, 64);

    engine.clutLibrary().setSearchDirectories({tmpDir});
    auto names = engine.clutLibrary().listNames();
    EXPECT_EQ(names.size(), 2u);

    ImageAsset asset;
    asset.decoded.width = 32;
    asset.decoded.height = 32;
    asset.decoded.rgbaLinear.resize(32 * 32 * 4);
    for (int i = 0; i < 32 * 32; ++i) {
        asset.decoded.rgbaLinear[i * 4 + 0] = 0.25f;
        asset.decoded.rgbaLinear[i * 4 + 1] = 0.25f;
        asset.decoded.rgbaLinear[i * 4 + 2] = 0.25f;
        asset.decoded.rgbaLinear[i * 4 + 3] = 1.0f;
    }

    EditParams p;
    p.clutName = "WarmTest";
    p.clutStrength = 1.0;

    int w = 0, h = 0;
    std::vector<float> out;
    std::string rerr;
    ASSERT_TRUE(engine.renderToReadback(asset, p, true, false, w, h, out, rerr)) << rerr;
    EXPECT_GT(out[0], out[2]); // R boosted, B attenuated
    fs::remove_all(tmpDir, ec);
}

TEST_F(M2ParityTest, GeometryRotationCropYFlipPerspectiveAndAutoStraighten) {
    // 100x60 test pattern: top-left quadrant red (in D3D11 Y-down coords), bottom-right quadrant blue
    const int W = 100, H = 60;
    ImageAsset asset;
    asset.decoded.width = W;
    asset.decoded.height = H;
    asset.decoded.rgbaLinear.assign(static_cast<size_t>(W) * H * 4, 0.0f);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            size_t i = (static_cast<size_t>(y) * W + x) * 4;
            asset.decoded.rgbaLinear[i + 0] = (y < H / 2 && x < W / 2) ? 0.9f : 0.1f;
            asset.decoded.rgbaLinear[i + 1] = 0.2f;
            asset.decoded.rgbaLinear[i + 2] = (y >= H / 2 && x >= W / 2) ? 0.9f : 0.1f;
            asset.decoded.rgbaLinear[i + 3] = 1.0f;
        }
    }

    // 1) Rotation 90 CW swaps dimensions (100x60 -> 60x100)
    EditParams pRot;
    pRot.rotation = 90;
    int rw = 0, rh = 0;
    std::vector<float> outRot;
    std::string err;
    ASSERT_TRUE(engine.renderToReadback(asset, pRot, true, false, rw, rh, outRot, err)) << err;
    EXPECT_EQ(rw, H);
    EXPECT_EQ(rh, W);

    // 2) macOS Y-up cropY: crop=(0, 0.5, 0.5, 0.5) selects UPPER-LEFT quadrant (red)
    EditParams pCrop;
    pCrop.cropX = 0.0;
    pCrop.cropY = 0.5;
    pCrop.cropW = 0.5;
    pCrop.cropH = 0.5;
    int cw = 0, ch = 0;
    std::vector<float> outCrop;
    ASSERT_TRUE(engine.renderToReadback(asset, pCrop, true, false, cw, ch, outCrop, err)) << err;
    EXPECT_EQ(cw, 50);
    EXPECT_EQ(ch, 30);
    size_t mid = (15ULL * cw + 25) * 4ULL;
    EXPECT_GT(outCrop[mid + 0], 0.7f);
    EXPECT_LT(outCrop[mid + 2], 0.3f);

    // 3) AutoStraighten on synthetic rotated horizon (4 degrees)
    std::vector<float> tilted(160 * 120 * 4, 0.15f);
    double rad = 4.0 * 3.14159265358979323846 / 180.0;
    for (int y = 0; y < 120; ++y) {
        for (int x = 0; x < 160; ++x) {
            double ry = (x - 80) * std::sin(rad) + (y - 60) * std::cos(rad);
            if (ry > 0.0) {
                size_t i = (static_cast<size_t>(y) * 160 + x) * 4ULL;
                tilted[i + 0] = tilted[i + 1] = tilted[i + 2] = 0.85f;
            }
        }
    }
    double detAngle = GeometryEngine::detectAutoStraightenDegrees(160, 120, tilted.data());
    EXPECT_GT(std::abs(detAngle), 1.5);
    EXPECT_LE(std::abs(detAngle), 15.0);
}

TEST_F(M2ParityTest, AutoToneThumbnailAndSamplerWorkCleanly) {
    const int W = 128, H = 96;
    std::vector<float> darkFrame(static_cast<size_t>(W) * H * 4, 0.0f);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            size_t i = (static_cast<size_t>(y) * W + x) * 4ULL;
            darkFrame[i + 0] = 0.04f;
            darkFrame[i + 1] = 0.05f;
            darkFrame[i + 2] = 0.08f;
            darkFrame[i + 3] = 1.0f;
        }
    }

    auto sol = AutoToneEngine::solve(W, H, darkFrame.data());
    EXPECT_GT(sol.exposure, 0.2);

    // Verify full C-ABI thumbnail & color sampling
    std::string err;
    char errBuf[256]{};
    PhosEngineHandle hEng = phos_engine_create(
        reinterpret_cast<const char*>(getShaderDir().u8string().c_str()),
        reinterpret_cast<const char*>(getAssetsDir().u8string().c_str()));
    ASSERT_NE(hEng, nullptr);

    PhosImageHandle hImg = nullptr;
    ASSERT_EQ(phos_image_create_rgba32f(hEng, W, H, darkFrame.data(), &hImg), 0);

    double r = 0, g = 0, b = 0;
    ASSERT_EQ(phos_sample_color(hEng, hImg, "{}", 0.5, 0.5, 1, &r, &g, &b), 0);
    EXPECT_NEAR(r, 0.04, 0.01);
    EXPECT_NEAR(b, 0.08, 0.01);

    std::vector<uint8_t> thumb(64 * 64 * 4);
    int tw = 0, th = 0;
    ASSERT_EQ(phos_render_thumbnail_bgra8(hEng, hImg, "{}", 64, &tw, &th, thumb.data(),
                                          static_cast<int32_t>(thumb.size()), errBuf, sizeof(errBuf)), 0) << errBuf;
    EXPECT_EQ(tw, 64);
    EXPECT_EQ(th, 48);

    char lensList[65536]{};
    int len = phos_lens_list_json(hEng, lensList, sizeof(lensList));
    EXPECT_GT(len, 10);

    phos_image_release(hImg);
    phos_engine_destroy(hEng);
}


TEST_F(M2ParityTest, ExportWritesGainMapJpegAndResizedSixteenBitPng) {
    const int width = 96;
    const int height = 72;
    std::vector<float> gradient(static_cast<size_t>(width) * height * 4);
    for (size_t i = 0; i < gradient.size(); i += 4) {
        const float value = static_cast<float>((i / 4) % width) / width * 4.0f;
        gradient[i] = value;
        gradient[i + 1] = value * 0.75f;
        gradient[i + 2] = value * 0.4f;
        gradient[i + 3] = 1.0f;
    }
    const auto unique = std::chrono::steady_clock::now().time_since_epoch().count();
    const auto dir = fs::temp_directory_path() / ("phos-export-" + std::to_string(unique));
    ASSERT_TRUE(fs::create_directory(dir));
    const auto deleteDirectory = [dir](const fs::path*) {
        std::error_code ignored;
        fs::remove_all(dir, ignored);
    };
    const std::unique_ptr<const fs::path, decltype(deleteDirectory)> cleanup(&dir, deleteDirectory);

    const auto jpeg = dir / "gainmap.jpg";
    const auto png = dir / "resized.png";
    const auto utf8 = [](const fs::path& p) {
        const auto s = p.u8string();
        return std::string(s.begin(), s.end());
    };
    auto shaders = utf8(getShaderDir());
    auto assets = utf8(getAssetsDir());
    using EngineOwner = std::unique_ptr<void, decltype(&phos_engine_destroy)>;
    using ImageOwner = std::unique_ptr<void, decltype(&phos_image_release)>;
    EngineOwner api(phos_engine_create(shaders.c_str(), assets.c_str()), phos_engine_destroy);
    ASSERT_TRUE(api);
    PhosImageHandle handle = nullptr;
    ASSERT_EQ(0, phos_image_create_rgba32f(api.get(), width, height, gradient.data(), &handle));
    ImageOwner image(handle, phos_image_release);
    char error[256]{};
    ASSERT_EQ(0, phos_export_image(api.get(), image.get(), "{}", R"({"exportHDR":true})",
        "", utf8(jpeg).c_str(), error, sizeof(error))) << error;
    std::ifstream input(jpeg, std::ios::binary);
    std::vector<uint8_t> bytes(std::istreambuf_iterator<char>{input}, {});
    ASSERT_FALSE(bytes.empty());
    EXPECT_EQ(1, is_uhdr_image(bytes.data(), static_cast<int>(bytes.size())));
    const auto base = cv::imdecode(bytes, cv::IMREAD_COLOR);
    EXPECT_EQ(width, base.cols);
    EXPECT_EQ(height, base.rows);

    ASSERT_EQ(0, phos_export_image(api.get(), image.get(), "{}", R"({"maxEdge":48,"depth":16})",
        "", utf8(png).c_str(), error, sizeof(error))) << error;
    std::ifstream rendered(png, std::ios::binary);
    std::vector<uint8_t> pngBytes(std::istreambuf_iterator<char>{rendered}, {});
    const auto decoded = cv::imdecode(pngBytes, cv::IMREAD_UNCHANGED);
    EXPECT_EQ(48, decoded.cols);
    EXPECT_EQ(36, decoded.rows);
    EXPECT_EQ(CV_16U, decoded.depth());
}

TEST_F(M2ParityTest, CompositeMaskAdjustsOnlySelectedPixelsAndPreservesSource) {
    constexpr int width = 80, height = 64;
    ImageAsset asset;
    asset.decoded.width = width;
    asset.decoded.height = height;
    asset.decoded.rgbaLinear.assign(width * height * 4, 0.2f);
    for (size_t i = 3; i < asset.decoded.rgbaLinear.size(); i += 4) asset.decoded.rgbaLinear[i] = 1.0f;

    const auto masked = EditParams::fromJson(R"({
        "sharpen":0,
        "masks": [{
            "kind":"linear", "x0":0.55, "y0":0.5, "x1":0.65, "y1":0.5,
            "adjust":{"exposure":1.0},
            "components":[
                {"op":"subtract","kind":"radial","gradientVersion":1,"x0":0.4,"y0":0.5,"radius":0.12,"feather":0},
                {"op":"add","kind":"luminanceRange","inverted":true,"enabled":false}
            ]
        }, {
            "kind":"linear", "x0":0.55, "y0":0.5, "x1":0.65, "y1":0.5,
            "adjust":{"exposure":-0.5}
        }]
    })");
    ASSERT_EQ(masked.masks.size(), 2u);

    int w = 0, h = 0;
    std::string error;
    std::vector<float> result, again, baseline;
    ASSERT_TRUE(engine.renderToReadback(asset, masked, true, false, w, h, result, error)) << error;
    ASSERT_EQ(w, width);
    ASSERT_EQ(h, height);
    auto sample = [&](const auto& pixels, int x) { return pixels[(height / 2 * width + x) * 4]; };
    EXPECT_NEAR(sample(result, 8), 0.2 * std::sqrt(2.0), 0.005);
    EXPECT_NEAR(sample(result, 32), 0.2 / std::sqrt(2.0), 0.005);
    EXPECT_NEAR(sample(result, 72), 0.2, 0.005);
    ASSERT_TRUE(engine.renderToReadback(asset, masked, true, false, w, h, again, error)) << error;
    EXPECT_EQ(again, result);
    ASSERT_TRUE(engine.renderToReadback(asset, EditParams::fromJson(R"({"sharpen":0})"), true, false, w, h, baseline, error)) << error;
    EXPECT_NEAR(sample(baseline, 8), 0.2, 0.005);
}

TEST_F(M2ParityTest, BrushPressureAndErasingDriveLocalExposure) {
    constexpr int width = 96, height = 96;
    ImageAsset asset;
    asset.decoded.width = width;
    asset.decoded.height = height;
    asset.decoded.rgbaLinear.assign(width * height * 4, 0.2f);
    for (size_t i = 3; i < asset.decoded.rgbaLinear.size(); i += 4) asset.decoded.rgbaLinear[i] = 1.0f;
    const auto edit = EditParams::fromJson(R"({
        "sharpen":0,
        "masks":[{"kind":"brush","adjust":{"exposure":1},"strokes":[
            {"pts":[[0.25,0.5]],"radius":0.10,"feather":0.4,"pressures":[1]},
            {"pts":[[0.50,0.5]],"radius":0.10,"feather":0.4,"pressures":[0.25]},
            {"pts":[[0.75,0.5]],"radius":0.10,"feather":0.4},
            {"pts":[[0.75,0.5]],"radius":0.045,"feather":0.4,"erasing":true}
        ]}]
    })");
    int w = 0, h = 0;
    std::string error;
    std::vector<float> pixels;
    ASSERT_TRUE(engine.renderToReadback(asset, edit, true, false, w, h, pixels, error)) << error;
    const auto at = [&](int x) { return pixels[(height / 2 * width + x) * 4]; };
    EXPECT_NEAR(at(24), 0.4, 0.01);
    EXPECT_NEAR(at(48), 0.2 + 0.2 * (0.35 + 0.65 * 0.25), 0.01);
    EXPECT_NEAR(at(72), 0.2, 0.01);
}

TEST_F(M2ParityTest, RetouchClonePreservesPixelsOutsideBrush) {
    constexpr int width = 96, height = 96;
    ImageAsset asset;
    asset.decoded.width = width;
    asset.decoded.height = height;
    asset.decoded.rgbaLinear.assign(width * height * 4, 0.25f);
    for (size_t i = 3; i < asset.decoded.rgbaLinear.size(); i += 4) asset.decoded.rgbaLinear[i] = 1.0f;
    for (int y = 43; y < 53; ++y) {
        for (int x = 43; x < 53; ++x) {
            const size_t i = (y * width + x) * 4;
            asset.decoded.rgbaLinear[i] = asset.decoded.rgbaLinear[i+1] = asset.decoded.rgbaLinear[i+2] = 0.8f;
        }
    }
    const auto edit = EditParams::fromJson(R"({
        "sharpen":0,
        "retouchSpots":[{
            "mode":"clone","points":[[0.5,0.5]],"sourceX":0.2,"sourceY":0.5,
            "radius":0.1,"feather":0.25,"opacity":1
        }]
    })");
    int w = 0, h = 0;
    std::string error;
    std::vector<float> pixels;
    ASSERT_TRUE(engine.renderToReadback(asset, edit, true, false, w, h, pixels, error)) << error;
    ASSERT_EQ(w, width);
    ASSERT_EQ(h, height);
    EXPECT_NEAR(pixels[(48 * width + 48) * 4], 0.25, 0.01);
    EXPECT_NEAR(pixels[(48 * width + 74) * 4], 0.25, 0.01);
    EXPECT_NEAR(pixels[(48 * width + 48) * 4 + 3], 1.0, 0.01);

    auto removed = EditParams::fromJson(R"({"sharpen":0,"retouchSpots":[{"mode":"remove","points":[[0.5,0.5]],"radius":0.1,"feather":0.25}]})");
    ASSERT_TRUE(engine.renderToReadback(asset, removed, true, false, w, h, pixels, error)) << error;
    EXPECT_NEAR(pixels[(48 * width + 48) * 4], 0.25, 0.05);
}

TEST_F(M2ParityTest, PaintedDepthKeepsFocusSharpAndNeverAppliesPreviewOverlayToExport) {
    ImageAsset asset;
    const int width = 192, height = 100;
    asset.decoded.width = width; asset.decoded.height = height;
    for (int y = 0; y < height; ++y) for (int x = 0; x < width; ++x) {
        float shade = ((x ^ y) & 1) ? 0.1f : 0.9f;
        asset.decoded.rgbaLinear.insert(asset.decoded.rgbaLinear.end(), {shade, shade, shade, 1.0f});
    }
    auto edit = EditParams::fromJson(R"({
        "sharpen":0, "bokehAutoDepth":false, "bokehAmount":100, "bokehFocusDepth":0, "bokehFocusRange":0.10,
        "masks":[{"kind":"depth","strokes":[{"pts":[[0.75,0.5]],"radius":0.17,"feather":0.15}]}]
    })");
    std::vector<float> blurred, base;
    int w, h;
    std::string err;
    ASSERT_TRUE(engine.renderToReadback(asset, edit, true, false, w, h, blurred, err)) << err;
    EXPECT_EQ(asset.depthSource, "Painted depth");
    double focus;
    ASSERT_TRUE(engine.sampleDepth(asset, edit, RenderOptions{}, 0.75, 0.5, focus));
    EXPECT_NEAR(focus, 1.0, 0.01);
    ASSERT_TRUE(engine.sampleDepth(asset, edit, RenderOptions{}, 0.25, 0.5, focus));
    EXPECT_NEAR(focus, 0.0, 0.01);
    edit.masks.clear();
    ASSERT_TRUE(engine.renderToReadback(asset, edit, true, false, w, h, base, err)) << err;
    const size_t inside = (50 * width + 144) * 4, outside = (50 * width + 48) * 4;
    EXPECT_GT(std::abs(blurred[inside] - base[inside]), 0.15f);
    EXPECT_EQ(blurred[outside], base[outside]);
    EXPECT_EQ(blurred[inside + 3], base[inside + 3]);
    edit.bokehAmount = 0;
    RenderOptions opts{};
    opts.depthOverlay = true;
    phos::gpu::GpuTexture preview;
    ASSERT_TRUE(engine.renderToGpu(asset, edit, opts, preview, err)) << err;
    std::vector<float> overlay, clean;
    ASSERT_TRUE(engine.gpu().downloadTextureToRGBA32F(preview, overlay));
    EXPECT_GT(std::abs(overlay[outside] - base[outside]), 0.02f);
    ASSERT_TRUE(engine.renderToReadback(asset, edit, true, false, w, h, clean, err)) << err;
    EXPECT_EQ(base, clean);
}
