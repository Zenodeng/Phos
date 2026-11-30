#include <gtest/gtest.h>
#include "phos_capi.h"
#include "core/brush_mask.h"
#include "core/clut_library.h"
#include "core/dcp_profile_engine.h"
#include "core/edit_params.h"
#include "core/film_print.h"
#include "core/geometry_engine.h"
#include "core/guided_upright.h"
#include "core/panorama_engine.h"
#include "core/render_engine.h"
#include "core/soft_proof_engine.h"
#include "io/image_export.h"

#include <cmath>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <vector>

namespace fs = std::filesystem;
using namespace phos::core;

namespace {

fs::path shaderDirFromEnv() {
    if (const char* env = std::getenv("PHOS_SHADER_DIR"); env && *env) return fs::path(env);
    return fs::path("shaders");
}

fs::path assetsDirFromEnv() {
    if (const char* env = std::getenv("PHOS_ASSETS_DIR"); env && *env) return fs::path(env);
    return fs::path("../assets");
}

std::vector<float> makeRichColorChart(int w, int h) {
    std::vector<float> buf(static_cast<size_t>(w) * h * 4ULL, 1.0f);
    for (int y = 0; y < h; ++y) {
        float v = static_cast<float>(y) / std::max(1, h - 1);
        for (int x = 0; x < w; ++x) {
            float u = static_cast<float>(x) / std::max(1, w - 1);
            size_t o = (static_cast<size_t>(y) * w + x) * 4ULL;
            buf[o + 0] = 0.05f + 0.90f * u;
            buf[o + 1] = 0.05f + 0.85f * v;
            buf[o + 2] = 0.08f + 0.80f * (1.0f - 0.5f * (u + v));
            buf[o + 3] = 1.0f;
        }
    }
    return buf;
}

double meanAbsDiff(const std::vector<float>& a, const std::vector<float>& b) {
    if (a.size() != b.size() || a.empty()) return 1e9;
    double sum = 0.0;
    size_t cnt = 0;
    for (size_t i = 0; i + 3 < a.size(); i += 4) {
        sum += std::abs(a[i] - b[i]) + std::abs(a[i + 1] - b[i + 1]) + std::abs(a[i + 2] - b[i + 2]);
        cnt += 3;
    }
    return sum / std::max<size_t>(1, cnt);
}

// Builds a valid minimal TIFF/IFD .dcp binary buffer in little-endian or big-endian byte order.
std::vector<uint8_t> buildSyntheticDcp(bool bigEndian) {
    std::vector<uint8_t> out;
    auto pushU16 = [&](uint16_t v) {
        if (bigEndian) { out.push_back((v >> 8) & 0xFF); out.push_back(v & 0xFF); }
        else { out.push_back(v & 0xFF); out.push_back((v >> 8) & 0xFF); }
    };
    auto pushU32 = [&](uint32_t v) {
        if (bigEndian) {
            out.push_back((v >> 24) & 0xFF); out.push_back((v >> 16) & 0xFF);
            out.push_back((v >> 8) & 0xFF);  out.push_back(v & 0xFF);
        } else {
            out.push_back(v & 0xFF);         out.push_back((v >> 8) & 0xFF);
            out.push_back((v >> 16) & 0xFF); out.push_back((v >> 24) & 0xFF);
        }
    };
    auto pushF32 = [&](float f) {
        uint32_t bits = 0;
        std::memcpy(&bits, &f, 4);
        pushU32(bits);
    };

    // TIFF header (8 bytes): magic 0x4352 (DCP)
    out.push_back(bigEndian ? 'M' : 'I');
    out.push_back(bigEndian ? 'M' : 'I');
    pushU16(0x4352);
    pushU32(8); // IFD at offset 8

    // 3 entries: ProfileName (50936), ColorMatrix1 (50721), ProfileToneCurve (50940)
    const uint16_t numEntries = 3;
    pushU16(numEntries);
    const uint32_t dataBase = 8 + 2 + numEntries * 12 + 4;

    const std::string profName = "SyntheticTestDCP";
    const uint32_t nameLen = static_cast<uint32_t>(profName.size() + 1);
    const uint32_t nameOff = dataBase;
    const uint32_t matOff = nameOff + ((nameLen + 3u) & ~3u);
    const uint32_t curveOff = matOff + 9 * 8; // 9 SRATIONALs (72 bytes)

    // Entry 1: ColorMatrix1 (50721, SRATIONAL=10, count=9)
    pushU16(50721); pushU16(10); pushU32(9); pushU32(matOff);
    // Entry 2: ProfileName (50936, ASCII=2, count=nameLen)
    pushU16(50936); pushU16(2); pushU32(nameLen); pushU32(nameOff);
    // Entry 3: ProfileToneCurve (50940, FLOAT=11, count=6 -> 3 (x,y) pairs)
    pushU16(50940); pushU16(11); pushU32(6); pushU32(curveOff);
    // Next IFD = 0
    pushU32(0);

    // Payload: ProfileName
    for (char c : profName) out.push_back(static_cast<uint8_t>(c));
    out.push_back(0);
    while (out.size() < matOff) out.push_back(0);

    // Payload: ColorMatrix1 (slightly warm identity-like XYZ->Cam)
    const int32_t mat[9] = {9500, 300, 200, 150, 9700, 150, 100, 200, 9700};
    for (int i = 0; i < 9; ++i) {
        pushU32(static_cast<uint32_t>(mat[i]));
        pushU32(10000u);
    }

    // Payload: ProfileToneCurve (0,0), (0.5, 0.58), (1.0, 1.0)
    const float curve[6] = {0.0f, 0.0f, 0.5f, 0.58f, 1.0f, 1.0f};
    for (float v : curve) pushF32(v);
    return out;
}

} // namespace

TEST(V49ParityTest, FilmPrintAllPresetsAndNeutralStrength) {
    RenderEngine engine;
    std::string err;
    ASSERT_TRUE(engine.initialize(shaderDirFromEnv(), assetsDirFromEnv(), err)) << err;

    const int W = 96, H = 64;
    ImageAsset img;
    img.decoded.width = W; img.decoded.height = H;
    img.decoded.rgbaLinear = makeRichColorChart(W, H);

    EditParams base;
    base.sharpen = 0.0;
    std::vector<float> outBase;
    int ow = 0, oh = 0;
    ASSERT_TRUE(engine.renderToReadback(img, base, true, false, ow, oh, outBase, err)) << err;

    // Strength = 0 must match identity
    EditParams zeroStr = base;
    zeroStr.filmPrintPreset = "cinePrint";
    zeroStr.filmPrintStrength = 0.0;
    std::vector<float> outZero;
    ASSERT_TRUE(engine.renderToReadback(img, zeroStr, true, false, ow, oh, outZero, err)) << err;
    EXPECT_LT(meanAbsDiff(outBase, outZero), 1e-4);

    const std::vector<std::string> presets = {"naturalNegative", "cinePrint", "slideVivid", "pastelAiry"};
    std::vector<std::vector<float>> outputs;
    for (const auto& pid : presets) {
        EditParams ep = base;
        ep.filmPrintPreset = pid;
        ep.filmPrintStrength = 1.0;
        ep.filmPrintDIR = 20.0;
        ep.filmPrintWarmth = 10.0;
        std::vector<float> out;
        ASSERT_TRUE(engine.renderToReadback(img, ep, true, false, ow, oh, out, err)) << err;
        for (float v : out) {
            ASSERT_TRUE(std::isfinite(v));
            // FilmPrint partial outset + OKLCH gamut compress preserves extended scRGB wide-gamut headroom (matching upstream Metal)
            EXPECT_GT(v, -0.15f);
            EXPECT_LT(v, 4.0f);
        }
        EXPECT_GT(meanAbsDiff(outBase, out), 0.005) << "Preset " << pid << " had no visible effect";
        outputs.push_back(std::move(out));
    }

    // All 4 presets must be mutually distinct
    for (size_t i = 0; i < outputs.size(); ++i) {
        for (size_t j = i + 1; j < outputs.size(); ++j) {
            EXPECT_GT(meanAbsDiff(outputs[i], outputs[j]), 0.002)
                << "Presets " << presets[i] << " and " << presets[j] << " collapsed";
        }
    }
}

TEST(V49ParityTest, CubeParserBomCommentsDomainAnd1DSkip) {
    fs::path tmpDir = fs::temp_directory_path() / "phos_v49_lut_test";
    std::error_code ec;
    fs::remove_all(tmpDir, ec);
    fs::create_directories(tmpDir);

    // 1. 3D .cube with UTF-8 BOM, inline # comment, and custom DOMAIN_MIN/MAX
    fs::path cube3d = tmpDir / "custom_3d.cube";
    {
        std::ofstream ofs(cube3d, std::ios::binary);
        ofs << "\xEF\xBB\xBF"; // UTF-8 BOM
        ofs << "TITLE \"WarmShift\" # inline comment\n";
        ofs << "LUT_3D_SIZE 2 # 2x2x2 cube\n";
        ofs << "DOMAIN_MIN 0.1 0.1 0.1\n";
        ofs << "DOMAIN_MAX 0.9 0.9 0.9\n";
        for (int b = 0; b < 2; ++b) {
            for (int g = 0; g < 2; ++g) {
                for (int r = 0; r < 2; ++r) {
                    ofs << std::min(1.0, r * 0.9 + 0.1) << " " << (g * 0.85) << " " << (b * 0.8) << " # pt\n";
                }
            }
        }
    }

    // 2. 1D .cube (should be skipped cleanly by ClutLibrary directory scan!)
    fs::path cube1d = tmpDir / "shaper_1d.cube";
    {
        std::ofstream ofs(cube1d);
        ofs << "TITLE \"1D Shaper\"\nLUT_1D_SIZE 4\n0 0 0\n0.3 0.3 0.3\n0.7 0.7 0.7\n1 1 1\n";
    }

    ClutTable3D table;
    std::string err;
    ASSERT_TRUE(ClutLibrary::loadCubeFile(cube3d, table, err)) << err;
    EXPECT_EQ(table.size, 64);
    EXPECT_EQ(table.rgba32f.size(), 64u * 64u * 64u * 4u);
    // At input 0.5 (which is midpoint of [0.1, 0.9]), red should map to ~0.55
    size_t midIdx = (32u * 64u * 64u + 32u * 64u + 32u) * 4u;
    EXPECT_NEAR(table.rgba32f[midIdx + 0], 0.55f, 0.03f);

    ClutLibrary lib;
    lib.setSearchDirectories({tmpDir});
    auto names = lib.listNames();
    ASSERT_EQ(names.size(), 1u);
    EXPECT_EQ(names[0], "custom_3d.cube");

    // 3. Test importLutFile copies into 我的LUT/已导入/
    fs::path importSrc = tmpDir / "external_source.cube";
    fs::copy_file(cube3d, importSrc, fs::copy_options::overwrite_existing);
    fs::path importRoot = tmpDir / "user_root";
    ClutLibrary lib2;
    lib2.setSearchDirectories({importRoot});
    std::string relName;
    ASSERT_TRUE(lib2.importLutFile(importSrc, relName, err)) << err;
    EXPECT_NE(relName.find("external_source.cube"), std::string::npos);

    fs::remove_all(tmpDir, ec);
}

TEST(V49ParityTest, AutoStraightenMultiCueAndKeystoneSuppression) {
    const int W = 320, H = 200;

    // 1. Tilted horizon: sky bright on top, ground dark on bottom, tilted down-right by +5 deg in Y-down space
    // In geometry_warp.hlsl, negative straighten rotates counter-clockwise to level a down-right horizon.
    std::vector<float> horizon(static_cast<size_t>(W) * H * 4ULL, 1.0f);
    const double slope = std::tan(5.0 * 3.14159265358979323846 / 180.0);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            double splitY = H * 0.5 + (x - W * 0.5) * slope;
            float v = (y < splitY) ? 0.85f : 0.12f;
            size_t o = (static_cast<size_t>(y) * W + x) * 4ULL;
            horizon[o + 0] = v; horizon[o + 1] = v; horizon[o + 2] = v;
        }
    }
    auto resH = GeometryEngine::detectAutoStraighten(W, H, horizon.data());
    EXPECT_TRUE(resH.valid);
    EXPECT_NEAR(resH.angle, -5.0, 1.0);

    // 2. Symmetric upward keystone convergence (left wall tilts right +6 deg, right wall tilts left -6 deg)
    // True camera roll is 0 deg; multi-cue detector must NOT confuse symmetric convergence for camera roll!
    std::vector<float> keystone(static_cast<size_t>(W) * H * 4ULL, 1.0f);
    for (int y = 0; y < H; ++y) {
        double t = static_cast<double>(y) / (H - 1); // 0 at top, 1 at bottom
        double leftEdge = W * (0.28 - 0.08 * t);
        double rightEdge = W * (0.72 + 0.08 * t);
        for (int x = 0; x < W; ++x) {
            float v = (x >= leftEdge && x <= rightEdge) ? 0.20f : 0.82f;
            size_t o = (static_cast<size_t>(y) * W + x) * 4ULL;
            keystone[o + 0] = v; keystone[o + 1] = v; keystone[o + 2] = v;
        }
    }
    auto resK = GeometryEngine::detectAutoStraighten(W, H, keystone.data());
    EXPECT_NEAR(resK.angle, 0.0, 1.2);
}

TEST(V49ParityTest, GuidedUprightSolveAndGpuRender) {
    std::vector<UprightGuide> guides;
    // Two converging vertical building edges + one slightly tilted roof horizontal (Y-up normalized)
    guides.push_back(UprightGuide{0.25, 0.15, 0.30, 0.85});
    guides.push_back(UprightGuide{0.75, 0.15, 0.70, 0.85});
    guides.push_back(UprightGuide{0.22, 0.20, 0.78, 0.23});

    auto sol = GuidedUprightEngine::solve(guides, 600.0, 400.0, true);
    ASSERT_TRUE(sol.has_value());
    EXPECT_GT(sol->outputWidth, 100.0);
    EXPECT_GT(sol->outputHeight, 100.0);

    // Round-trip coordinate mapping
    auto mapped = sol->mapSourceNormalizedToOutput(0.5, 0.5);
    auto back = sol->mapOutputNormalizedToSource(mapped[0], mapped[1]);
    EXPECT_NEAR(back[0], 0.5, 1e-4);
    EXPECT_NEAR(back[1], 0.5, 1e-4);

    // Verify GPU render with constrainCrop = true has no black borders on a bright uniform chart
    RenderEngine engine;
    std::string err;
    ASSERT_TRUE(engine.initialize(shaderDirFromEnv(), assetsDirFromEnv(), err)) << err;
    ImageAsset img;
    img.decoded.width = 120; img.decoded.height = 80;
    img.decoded.rgbaLinear.assign(120u * 80u * 4u, 0.6f);
    for (size_t i = 3; i < img.decoded.rgbaLinear.size(); i += 4) img.decoded.rgbaLinear[i] = 1.0f;

    EditParams ep;
    ep.sharpen = 0.0;
    ep.uprightGuides = guides;
    ep.uprightConstrainCrop = true;
    int ow = 0, oh = 0;
    std::vector<float> out;
    ASSERT_TRUE(engine.renderToReadback(img, ep, true, false, ow, oh, out, err)) << err;
    ASSERT_GT(ow, 20);
    ASSERT_GT(oh, 20);
    // Check all 4 corners are bright (~0.6), proving zero black corner triangles
    const int corners[4][2] = {{1, 1}, {ow - 2, 1}, {1, oh - 2}, {ow - 2, oh - 2}};
    for (auto& c : corners) {
        size_t o = (static_cast<size_t>(c[1]) * ow + c[0]) * 4ULL;
        EXPECT_GT(out[o + 0], 0.45f) << "Black border leaked at corner (" << c[0] << "," << c[1] << ")";
    }
}

TEST(V49ParityTest, DcpBinaryParserAndBuiltinCubes) {
    // Test both little-endian and big-endian binary TIFF/IFD .dcp parsing
    for (bool be : {false, true}) {
        auto bytes = buildSyntheticDcp(be);
        DcpProfile prof;
        std::string err;
        ASSERT_TRUE(DcpProfileEngine::parseDcpBytes(bytes.data(), bytes.size(), "test.dcp", prof, err)) << err;
        EXPECT_EQ(prof.name, "SyntheticTestDCP");
        ASSERT_EQ(prof.colorMatrix1.size(), 9u);
        ASSERT_EQ(prof.toneCurve.size(), 3u);
        EXPECT_NEAR(prof.toneCurve[1].y, 0.58, 1e-4);
    }

    DcpProfileEngine dcpEngine;
    std::vector<float> flatCube, vividCube, portraitCube;
    ASSERT_TRUE(dcpEngine.buildCubeRgba32f(DcpProfileEngine::kFlatBuiltinId, 1.0, 5500.0, false, flatCube));
    ASSERT_TRUE(dcpEngine.buildCubeRgba32f(DcpProfileEngine::kVividBuiltinId, 1.0, 5500.0, false, vividCube));
    ASSERT_TRUE(dcpEngine.buildCubeRgba32f(DcpProfileEngine::kPortraitBuiltinId, 1.0, 5500.0, false, portraitCube));
    EXPECT_EQ(flatCube.size(), 33u * 33u * 33u * 4u);
    EXPECT_GT(meanAbsDiff(flatCube, vividCube), 0.01);
    EXPECT_GT(meanAbsDiff(vividCube, portraitCube), 0.005);
}

TEST(V49ParityTest, SoftProofLittleCmsAndGamutWarning) {
    SoftProofEngine sp;
    SoftProofConfig cfg;
    cfg.enabled = true;
    cfg.profileId = "genericCMYK";
    cfg.intent = "perceptual";
    cfg.simulatePaperAndInk = false;
    cfg.gamutWarning = false;

    std::vector<float> cubeNoPaper, cubePaper, cubeGamut;
    ASSERT_TRUE(sp.buildProofCubeRgba32f(cfg, cubeNoPaper));
    EXPECT_EQ(cubeNoPaper.size(), 33u * 33u * 33u * 4u);

    // Paper/ink simulation must lift pure black (index 0,0,0) above non-paper black
    cfg.simulatePaperAndInk = true;
    ASSERT_TRUE(sp.buildProofCubeRgba32f(cfg, cubePaper));
    EXPECT_GT(cubePaper[0], cubeNoPaper[0] + 0.002f);

    // Gamut warning must mark highly saturated out-of-CMYK-gamut primary with cyan highlight
    cfg.simulatePaperAndInk = false;
    cfg.gamutWarning = true;
    ASSERT_TRUE(sp.buildProofCubeRgba32f(cfg, cubeGamut));
    EXPECT_GT(meanAbsDiff(cubeNoPaper, cubeGamut), 0.005);
}

TEST(V49ParityTest, PanoramaStitchTwoOverlappingFrames) {
    // Create a 320x160 richly textured synthetic scene and crop two 220x160 overlapping frames (55% overlap)
    const int sceneW = 320, sceneH = 160;
    const int frameW = 220, frameH = 160;
    const int shiftX = 100;

    std::vector<float> scene(static_cast<size_t>(sceneW) * sceneH * 4ULL, 1.0f);
    for (int y = 0; y < sceneH; ++y) {
        for (int x = 0; x < sceneW; ++x) {
            float fx = static_cast<float>(x);
            float fy = static_cast<float>(y);
            // Multi-frequency non-repeating features (grid + circles + gradients) for unambiguous NCC peak
            float r = 0.25f + 0.20f * std::sin(fx * 0.11f + fy * 0.05f) + 0.15f * std::cos(fx * 0.037f * (1.0f + 0.002f * fy));
            float g = 0.25f + 0.22f * std::cos(fy * 0.13f - fx * 0.04f) + 0.15f * std::sin((fx - 120.0f) * (fx - 120.0f) * 0.0005f);
            float b = 0.30f + 0.20f * std::sin((fx + fy) * 0.09f);
            if (((x / 18) + (y / 18)) % 3 == 0) { r += 0.25f; g -= 0.10f; }
            if ((x % 29 == 0) || (y % 23 == 0)) { b += 0.30f; }
            size_t o = (static_cast<size_t>(y) * sceneW + x) * 4ULL;
            scene[o + 0] = std::clamp(r, 0.02f, 0.95f);
            scene[o + 1] = std::clamp(g, 0.02f, 0.95f);
            scene[o + 2] = std::clamp(b, 0.02f, 0.95f);
            scene[o + 3] = 1.0f;
        }
    }

    auto extractFrame = [&](int x0) {
        std::vector<float> f(static_cast<size_t>(frameW) * frameH * 4ULL, 1.0f);
        for (int y = 0; y < frameH; ++y) {
            std::memcpy(&f[static_cast<size_t>(y) * frameW * 4ULL],
                        &scene[(static_cast<size_t>(y) * sceneW + x0) * 4ULL],
                        static_cast<size_t>(frameW) * 4ULL * sizeof(float));
        }
        return f;
    };

    std::vector<std::vector<float>> frames = {extractFrame(0), extractFrame(shiftX)};
    std::vector<std::pair<int, int>> sizes = {{frameW, frameH}, {frameW, frameH}};
    std::vector<double> focals = {35.0, 35.0};

    PanoramaStitchResult res;
    std::string err;
    ASSERT_TRUE(PanoramaEngine::stitchFrames(frames, sizes, focals, PanoramaProjection::Planar, true, res, err)) << err;
    EXPECT_EQ(res.usedFrames, 2);
    EXPECT_EQ(res.droppedFrames, 0);
    EXPECT_GT(res.width, frameW + 40);
    EXPECT_GT(res.height, frameH - 20);
    for (float v : res.rgbaLinear) {
        ASSERT_TRUE(std::isfinite(v));
    }
}

TEST(V49ParityTest, RapidInteractiveDraftMaskAndHistogramStress) {
    RenderEngine engine;
    std::string err;
    ASSERT_TRUE(engine.initialize(shaderDirFromEnv(), assetsDirFromEnv(), err)) << err;

    // 1600x1066 triggers draft proxy (1200px) vs normal preview (1600px) vs histogram proxy (384px)
    const int W = 1600, H = 1066;
    ImageAsset asset;
    asset.decoded.width = W;
    asset.decoded.height = H;
    asset.decoded.rgbaLinear = makeRichColorChart(W, H);

    EditParams ep;
    ep.exposure = 0.25;
    ep.contrast = 15.0;
    ep.highlights = -20.0;
    ep.shadows = 25.0;
    ep.filmPrintPreset = "naturalNegative";
    ep.filmPrintStrength = 0.7;

    // Add Linear + Brush + Person masks to exercise ONNX matte cache, brush cache, compiled matte cache, and global stage cache
    LocalMask mLin;
    mLin.base.kind = MaskKind::Linear;
    mLin.base.x0 = 0.5f; mLin.base.y0 = 0.8f; mLin.base.x1 = 0.5f; mLin.base.y1 = 0.2f;
    mLin.adjustment.exposure = 0.5;
    ep.masks.push_back(mLin);

    LocalMask mBrush;
    mBrush.base.kind = MaskKind::Brush;
    BrushStroke st;
    st.radius = 0.08f; st.feather = 0.5f;
    st.points = {{0.3f, 0.4f}, {0.5f, 0.5f}, {0.7f, 0.6f}};
    st.pressures = {1.0f, 1.0f, 1.0f};
    mBrush.base.strokes.push_back(st);
    mBrush.adjustment.saturation = 20.0;
    ep.masks.push_back(mBrush);

    LocalMask mPerson;
    mPerson.base.kind = MaskKind::Person;
    mPerson.adjustment.contrast = 12.0;
    ep.masks.push_back(mPerson);

    // 1. First render at normal preview resolution populates resolution-independent portrait matte
    RenderOptions normalOpts{};
    normalOpts.fullRes = false;
    normalOpts.isInteractiveDraft = false;
    phos::gpu::GpuTexture outTex;
    ASSERT_TRUE(engine.renderToGpu(asset, ep, normalOpts, outTex, err)) << err;
    ASSERT_TRUE(outTex.texture != nullptr);
    const std::string initialPortraitKey = asset.portraitKey;
    ASSERT_FALSE(initialPortraitKey.empty());

    // 2. Rapidly scrub mask sliders across 40 interactive draft frames interleaved with 384px histogram calls
    RenderOptions draftOpts{};
    draftOpts.fullRes = false;
    draftOpts.isInteractiveDraft = true;
    for (int i = 0; i < 40; ++i) {
        ep.masks[0].adjustment.exposure = -1.5 + 0.08 * i;
        ep.masks[1].adjustment.temperature = -30.0 + 1.5 * i;
        ep.masks[2].adjustment.shadows = -20.0 + 1.2 * i;
        phos::gpu::GpuTexture draftOut;
        ASSERT_TRUE(engine.renderToGpu(asset, ep, draftOpts, draftOut, err)) << err;
        EXPECT_EQ(draftOut.width, 1200);
        // Resolution-independent portrait key must NEVER thrash across 1600px -> 1200px -> 384px!
        EXPECT_EQ(asset.portraitKey, initialPortraitKey);

        if (i % 10 == 0) {
            std::array<int32_t, 256> r{}, g{}, b{}, l{};
            ASSERT_TRUE(engine.computeHistogram(asset, ep, r, g, b, l));
            EXPECT_EQ(asset.portraitKey, initialPortraitKey);
        }
    }

    // 3. Settle back to crisp preview resolution and verify caches stayed valid & GPU pool stayed bounded
    ASSERT_TRUE(engine.renderToGpu(asset, ep, normalOpts, outTex, err)) << err;
    EXPECT_EQ(outTex.width, W);
    EXPECT_EQ(asset.portraitKey, initialPortraitKey);
    EXPECT_FALSE(asset.compiledMaskMatteCache.empty());
    EXPECT_FALSE(asset.brushTextureCache.empty());
    EXPECT_FALSE(asset.globalStageKey.empty());
    EXPECT_LE(engine.gpu().pooledTextureCount(), 24u);
    EXPECT_LE(engine.gpu().pooledTextureBytes(), 160u * 1024u * 1024u);

    // 4. Verify depth + bokeh under interactive draft never crashes or fails
    ep.bokehAmount = 35.0;
    ep.bokehAutoDepth = true;
    phos::gpu::GpuTexture bokehDraft;
    ASSERT_TRUE(engine.renderToGpu(asset, ep, draftOpts, bokehDraft, err)) << err;
    ASSERT_TRUE(bokehDraft.texture != nullptr);
}

TEST(V49ParityTest, MaskRedOverlayAndRefineEdgesToggle) {
    RenderEngine engine;
    std::string err;
    ASSERT_TRUE(engine.initialize(shaderDirFromEnv(), assetsDirFromEnv(), err)) << err;

    const int W = 96, H = 64;
    ImageAsset img;
    img.decoded.width = W;
    img.decoded.height = H;
    img.decoded.rgbaLinear.assign(static_cast<size_t>(W) * H * 4ULL, 0.35f);
    for (size_t i = 3; i < img.decoded.rgbaLinear.size(); i += 4) img.decoded.rgbaLinear[i] = 1.0f;

    EditParams ep;
    ep.sharpen = 0.0;
    LocalMask m;
    m.id = "11111111-2222-3333-4444-555555555555";
    m.base.kind = MaskKind::Linear;
    m.base.x0 = 0.5f; m.base.y0 = 0.85f;
    m.base.x1 = 0.5f; m.base.y1 = 0.15f;
    // Intentionally leave m.adjustment completely neutral: red overlay MUST still render!
    ep.masks.push_back(m);

    RenderOptions noOverlay{};
    noOverlay.fullRes = true;
    phos::gpu::GpuTexture texNoOv;
    ASSERT_TRUE(engine.renderToGpu(img, ep, noOverlay, texNoOv, err)) << err;
    std::vector<float> bufNoOv;
    ASSERT_TRUE(engine.gpu().downloadTextureToRGBA32F(texNoOv, bufNoOv));

    RenderOptions withOverlay{};
    withOverlay.fullRes = true;
    withOverlay.maskOverlayId = "11111111-2222-3333-4444-555555555555";
    phos::gpu::GpuTexture texOv;
    ASSERT_TRUE(engine.renderToGpu(img, ep, withOverlay, texOv, err)) << err;
    std::vector<float> bufOv;
    ASSERT_TRUE(engine.gpu().downloadTextureToRGBA32F(texOv, bufOv));

    // Top row (y = 2, Y-up = ~0.97 -> near y0=0.85 -> mask ~ 1.0) should be tinted red
    size_t topIdx = (static_cast<size_t>(2) * W + W / 2) * 4ULL;
    EXPECT_GT(bufOv[topIdx + 0], bufOv[topIdx + 1] + 0.15f);
    EXPECT_GT(bufOv[topIdx + 0], bufOv[topIdx + 2] + 0.15f);

    // Bottom row (y = H - 3, Y-up = ~0.04 -> past y1=0.15 -> mask ~ 0.0) should match un-overlaid neutral gray
    size_t botIdx = (static_cast<size_t>(H - 3) * W + W / 2) * 4ULL;
    EXPECT_NEAR(bufOv[botIdx + 0], bufNoOv[botIdx + 0], 1e-3f);
    EXPECT_NEAR(bufOv[botIdx + 1], bufNoOv[botIdx + 1], 1e-3f);

    // Toggle refineEdges on a vision mask + invalidateAiMaskCache must succeed cleanly
    LocalMask sky;
    sky.id = "aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee";
    sky.base.kind = MaskKind::Sky;
    sky.refineEdges = true;
    sky.adjustment.exposure = -0.5;
    ep.masks = {sky};
    phos::gpu::GpuTexture texRefOn, texRefOff;
    ASSERT_TRUE(engine.renderToGpu(img, ep, noOverlay, texRefOn, err)) << err;
    ep.masks[0].refineEdges = false;
    ASSERT_TRUE(engine.renderToGpu(img, ep, noOverlay, texRefOff, err)) << err;
    engine.invalidateAiMaskCache(img);
    EXPECT_TRUE(img.compiledMaskMatteCache.empty());
    EXPECT_TRUE(img.portraitKey.empty());
}

TEST(V49ParityTest, AutoMaskBrushRespectsColorBoundary) {
    const int W = 64, H = 64;
    // guideSrgb is packed RGB (3 floats per pixel): left half = blue, right half = red
    std::vector<float> guide(static_cast<size_t>(W) * H * 3ULL, 0.0f);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            size_t o = (static_cast<size_t>(y) * W + x) * 3ULL;
            if (x < W / 2) { guide[o] = 0.10f; guide[o + 1] = 0.20f; guide[o + 2] = 0.90f; }
            else           { guide[o] = 0.90f; guide[o + 1] = 0.15f; guide[o + 2] = 0.10f; }
        }
    }

    BrushStroke st;
    st.radius = 0.25f;
    st.feather = 0.2f;
    st.autoMask = true;
    st.autoMaskTolerance = 0.16f;
    st.hasSampleRGB = true;
    st.sampleRGB = {0.10f, 0.20f, 0.90f};
    st.points = {{0.5f, 0.5f}};
    st.pressures = {1.0f};

    auto mask = rasterizeBrushMask({st}, W, guide.data());
    ASSERT_EQ(mask.size(), static_cast<size_t>(W) * W * 4ULL);

    float leftVal = mask[(static_cast<size_t>(H / 2) * W + (W / 2 - 6)) * 4ULL];
    float rightVal = mask[(static_cast<size_t>(H / 2) * W + (W / 2 + 6)) * 4ULL];
    EXPECT_GT(leftVal, 0.70f);
    EXPECT_LT(rightVal, 0.05f);
}

TEST(V49ParityTest, NullAndMalformedJsonNeverCrashesFromJsonOrCAbi) {
    // Null fields and wrong types must never throw nlohmann::json::type_error
    const std::string nasty = R"({
        "exposure": 0.5,
        "clutName": null,
        "cameraProfileName": null,
        "filmPrintPreset": null,
        "contrast": "invalid_type",
        "masks": [{"id": null, "kind": "linear", "adjust": {"pointColor": {"sampleRGB": [0.5, null, 0.2]}}}]
    })";
    EditParams p = EditParams::fromJson(nasty);
    EXPECT_NEAR(p.exposure, 0.5, 1e-6);

    // Negative buffer sizes must be safely rejected without integer overflow
    auto sdir = shaderDirFromEnv().string();
    auto adir = assetsDirFromEnv().string();
    PhosEngineHandle eng = phos_engine_create(sdir.c_str(), adir.c_str());
    ASSERT_NE(eng, nullptr);
    std::vector<float> px(16 * 16 * 4, 0.5f);
    PhosImageHandle img = nullptr;
    ASSERT_EQ(phos_image_create_rgba32f(eng, 16, 16, px.data(), &img), 0);
    std::vector<float> outF(16 * 16 * 4);
    std::vector<uint8_t> outB(16 * 16 * 4);
    char errBuf[256]{};
    EXPECT_EQ(phos_render_readback_rgba32f(eng, img, nasty.c_str(), 1, 0, nullptr, nullptr, outF.data(), -100, errBuf, sizeof(errBuf)), 3);
    EXPECT_EQ(phos_render_thumbnail_bgra8(eng, img, nasty.c_str(), 16, nullptr, nullptr, outB.data(), -100, errBuf, sizeof(errBuf)), 3);
    phos_image_release(img);
    phos_engine_destroy(eng);
}

TEST(V49ParityTest, NeutralLocalMaskPoolSafetyAndCutoutPreservation) {
    RenderEngine engine;
    std::string err;
    ASSERT_TRUE(engine.initialize(shaderDirFromEnv(), assetsDirFromEnv(), err)) << err;

    const int W = 96, H = 64;
    ImageAsset img;
    img.decoded.width = W;
    img.decoded.height = H;
    img.decoded.rgbaLinear.resize(static_cast<size_t>(W) * H * 4ULL);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            size_t o = (static_cast<size_t>(y) * W + x) * 4ULL;
            bool center = (x > W / 4 && x < 3 * W / 4 && y > H / 4 && y < 3 * H / 4);
            img.decoded.rgbaLinear[o + 0] = center ? 0.75f : 0.08f;
            img.decoded.rgbaLinear[o + 1] = center ? 0.55f : 0.12f;
            img.decoded.rgbaLinear[o + 2] = center ? 0.35f : 0.15f;
            img.decoded.rgbaLinear[o + 3] = 1.0f;
        }
    }

    // 1. Neutral local point color swatch + zero-strength CLUT must NOT corrupt globalStageTex or double-recycle pool
    EditParams ep;
    ep.sharpen = 0.0;
    ep.exposure = 0.25;
    LocalMask neutralMask;
    neutralMask.id = "neutral-1";
    neutralMask.base.kind = MaskKind::Linear;
    neutralMask.base.x0 = 0.0f; neutralMask.base.y0 = 0.5f;
    neutralMask.base.x1 = 1.0f; neutralMask.base.y1 = 0.5f;
    PointColorSwatch neutralSw;
    neutralSw.enabled = true;
    neutralSw.hueShift = 0.0; neutralSw.chromaShift = 0.0; neutralSw.lumaShift = 0.0;
    neutralMask.adjustment.pointColors.push_back(neutralSw);
    neutralMask.adjustment.clutName = "nonexistent.cube";
    neutralMask.adjustment.clutStrength = 0.0;
    ep.masks.push_back(neutralMask);

    RenderOptions previewOpts{};
    previewOpts.fullRes = true;
    for (int i = 0; i < 6; ++i) {
        phos::gpu::GpuTexture out;
        ASSERT_TRUE(engine.renderToGpu(img, ep, previewOpts, out, err)) << err;
        engine.recycleIfPooled(out);
    }
    EXPECT_LE(engine.gpu().pooledTextureCount(), 24u);

    // 2. Foreground cutout followed by a second mask must preserve the foreground matte (not clobber cutoutMask)
    EditParams cutEp;
    cutEp.sharpen = 0.0;
    LocalMask fg;
    fg.id = "fg-1";
    fg.base.kind = MaskKind::Foreground;
    fg.base.enabled = true;
    fg.adjustment.exposure = 0.2;
    LocalMask second;
    second.id = "lin-2";
    second.base.kind = MaskKind::Linear;
    second.base.enabled = true;
    second.base.x0 = 0.0f; second.base.y0 = 0.0f;
    second.base.x1 = 0.01f; second.base.y1 = 0.01f; // nearly all 0 across image
    second.adjustment.exposure = -0.3;
    cutEp.masks = {fg, second};

    int ow = 0, oh = 0;
    std::vector<float> rgba;
    ASSERT_TRUE(engine.renderToReadback(img, cutEp, true, false, ow, oh, rgba, err, /*foregroundCutout=*/true)) << err;
    ASSERT_EQ(ow, W);
    ASSERT_EQ(oh, H);
    float maxAlpha = 0.0f;
    for (size_t i = 3; i < rgba.size(); i += 4) maxAlpha = std::max(maxAlpha, rgba[i]);
    EXPECT_GT(maxAlpha, 0.5f);
}

TEST(V49ParityTest, RetouchAddAndDeleteInvalidatesGlobalCache) {
    RenderEngine engine;
    std::string err;
    ASSERT_TRUE(engine.initialize(shaderDirFromEnv(), assetsDirFromEnv(), err)) << err;

    const int W = 64, H = 64;
    ImageAsset img;
    img.decoded.width = W;
    img.decoded.height = H;
    img.decoded.rgbaLinear.resize(static_cast<size_t>(W) * H * 4ULL);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            size_t o = (static_cast<size_t>(y) * W + x) * 4ULL;
            bool spot = (x >= 26 && x <= 38 && y >= 26 && y <= 38);
            img.decoded.rgbaLinear[o + 0] = spot ? 0.95f : 0.20f;
            img.decoded.rgbaLinear[o + 1] = spot ? 0.05f : 0.20f;
            img.decoded.rgbaLinear[o + 2] = spot ? 0.05f : 0.20f;
            img.decoded.rgbaLinear[o + 3] = 1.0f;
        }
    }

    auto centerRed = [&](const EditParams& p) {
        RenderOptions opts{};
        opts.fullRes = true;
        phos::gpu::GpuTexture tex;
        EXPECT_TRUE(engine.renderToGpu(img, p, opts, tex, err)) << err;
        std::vector<float> buf;
        EXPECT_TRUE(engine.gpu().downloadTextureToRGBA32F(tex, buf));
        engine.recycleIfPooled(tex);
        return buf[(static_cast<size_t>(32) * W + 32) * 4ULL];
    };

    EditParams clean;
    clean.sharpen = 0.0;
    float rBefore = centerRed(clean);
    EXPECT_GT(rBefore, 0.85f);

    // Add a Clone retouch spot over the bright red center copying from dark corner (0.15, 0.85)
    EditParams withSpot = clean;
    RetouchRegion spot;
    spot.mode = RetouchKind::Clone;
    spot.enabled = true;
    spot.opacity = 1.0f;
    spot.shape.radius = 0.18f;
    spot.shape.feather = 0.1f;
    spot.shape.points = {{0.5f, 0.5f}};
    spot.hasSource = true;
    spot.sourceX = 0.15f;
    spot.sourceY = 0.85f;
    withSpot.retouch.push_back(spot);

    float rRetouched = centerRed(withSpot);
    EXPECT_LT(rRetouched, 0.45f);

    // Removing the retouch spot MUST invalidate asset.globalStageTex and restore the original red pixel
    float rRestored = centerRed(clean);
    EXPECT_NEAR(rRestored, rBefore, 1e-2f);
}

TEST(V49ParityTest, AutoMaskGuideCachingAndFastRegionColorSampler) {
    RenderEngine engine;
    std::string err;
    ASSERT_TRUE(engine.initialize(shaderDirFromEnv(), assetsDirFromEnv(), err)) << err;

    const int W = 128, H = 96;
    ImageAsset img;
    img.decoded.width = W;
    img.decoded.height = H;
    img.decoded.rgbaLinear.resize(static_cast<size_t>(W) * H * 4ULL);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            size_t o = (static_cast<size_t>(y) * W + x) * 4ULL;
            img.decoded.rgbaLinear[o + 0] = x < W / 2 ? 0.10f : 0.80f;
            img.decoded.rgbaLinear[o + 1] = 0.30f;
            img.decoded.rgbaLinear[o + 2] = x < W / 2 ? 0.70f : 0.15f;
            img.decoded.rgbaLinear[o + 3] = 1.0f;
        }
    }

    EditParams ep;
    ep.sharpen = 0.0;
    std::array<double, 3> rgbL{}, rgbR{};
    ASSERT_TRUE(engine.sampleColor(img, ep, 0.25, 0.5, false, rgbL, err)) << err;
    ASSERT_TRUE(engine.sampleColor(img, ep, 0.75, 0.5, false, rgbR, err)) << err;
    EXPECT_NEAR(rgbL[0], 0.10, 0.02);
    EXPECT_NEAR(rgbL[2], 0.70, 0.02);
    EXPECT_NEAR(rgbR[0], 0.80, 0.02);
    EXPECT_NEAR(rgbR[2], 0.15, 0.02);

    // Auto-Mask brush caches guide on ImageAsset
    LocalMask bm;
    bm.id = "brush-auto";
    bm.base.kind = MaskKind::Brush;
    bm.base.enabled = true;
    BrushStroke st;
    st.radius = 0.15f;
    st.autoMask = true;
    st.hasSampleRGB = true;
    st.sampleRGB = {0.35f, 0.58f, 0.85f};
    st.points = {{0.25f, 0.5f}};
    bm.base.strokes.push_back(st);
    bm.adjustment.exposure = 0.4;
    ep.masks.push_back(bm);

    RenderOptions opts{};
    opts.fullRes = true;
    phos::gpu::GpuTexture tex;
    ASSERT_TRUE(engine.renderToGpu(img, ep, opts, tex, err)) << err;
    engine.recycleIfPooled(tex);
    EXPECT_FALSE(img.autoMaskGuideKey.empty());
    EXPECT_EQ(img.autoMaskGuideSrgb.size(), static_cast<size_t>(img.autoMaskGuideSide) * img.autoMaskGuideSide * 3ULL);

    engine.invalidateAiMaskCache(img);
    EXPECT_TRUE(img.autoMaskGuideSrgb.empty());
}

TEST(V49ParityTest, LensCorrectionZeroDistortionCropRatioIsIdentity) {
    RenderEngine engine;
    std::string err;
    ASSERT_TRUE(engine.initialize(shaderDirFromEnv(), assetsDirFromEnv(), err)) << err;

    const int W = 96, H = 64;
    ImageAsset img;
    img.decoded.width = W;
    img.decoded.height = H;
    img.decoded.rgbaLinear.resize(static_cast<size_t>(W) * H * 4ULL);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            size_t o = (static_cast<size_t>(y) * W + x) * 4ULL;
            img.decoded.rgbaLinear[o + 0] = static_cast<float>(x) / (W - 1);
            img.decoded.rgbaLinear[o + 1] = static_cast<float>(y) / (H - 1);
            img.decoded.rgbaLinear[o + 2] = 0.25f;
            img.decoded.rgbaLinear[o + 3] = 1.0f;
        }
    }

    EditParams ep;
    ep.sharpen = 0.0;
    ep.lensCorrection.enabled = true;
    ep.lensCorrection.cameraCrop = 1.5; // APS-C body with Full-Frame lens (crop = 1.0)
    ep.lensCorrection.hasDistortion = true;
    ep.lensCorrection.correctDistortion = true;
    ep.lensCorrection.distortion.model = "poly3";
    ep.lensCorrection.distortion.k1 = 0.0;
    ep.lensCorrection.distortion.crop = 1.0;

    int ow = 0, oh = 0;
    std::vector<float> out;
    ASSERT_TRUE(engine.renderToReadback(img, ep, true, false, ow, oh, out, err)) << err;
    // Pixel at (x=10, y=10) must NOT be zoomed by 1.5x
    size_t idx = (static_cast<size_t>(10) * W + 10) * 4ULL;
    EXPECT_NEAR(out[idx + 0], 10.0f / (W - 1), 0.02f);
    EXPECT_NEAR(out[idx + 1], 10.0f / (H - 1), 0.02f);
}
