#include <gtest/gtest.h>
#include "phos_capi.h"
#include "core/edit_params.h"
#include "core/film_print.h"
#include "core/render_engine.h"
#include "gpu/d3d11_context.h"
#include "gpu/d3d11_pipeline.h"
#include <cmath>
#include <cstdlib>
#include <filesystem>
#include <string>
#include <vector>

using namespace phos::core;
using namespace phos::gpu;

static std::filesystem::path getShaderDir() {
    if (const char* env = std::getenv("PHOS_SHADER_DIR")) {
        return std::filesystem::path(reinterpret_cast<const char8_t*>(env));
    }
    return std::filesystem::current_path() / "shaders";
}

static std::vector<float> makeTestGradientImage(int w, int h) {
    std::vector<float> img(static_cast<size_t>(w) * h * 4);
    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            float u = static_cast<float>(x) / static_cast<float>(std::max(1, w - 1));
            float v = static_cast<float>(y) / static_cast<float>(std::max(1, h - 1));
            size_t i = (static_cast<size_t>(y) * w + x) * 4;
            img[i + 0] = 0.02f + u * 1.4f;               // includes HDR >1.0 highlights
            img[i + 1] = 0.02f + v * 0.85f;
            img[i + 2] = 0.02f + (1.0f - u) * 0.65f;
            img[i + 3] = 1.0f;
        }
    }
    return img;
}

class GpuKernelTest : public ::testing::Test {
protected:
    void SetUp() override {
        std::string err;
        ASSERT_TRUE(engine.initialize(getShaderDir(), std::filesystem::current_path(), err)) << err;
        ASSERT_TRUE(engine.gpu().isAvailable());
    }
    void TearDown() override {
        engine.shutdown();
    }
    RenderEngine engine;
};

TEST_F(GpuKernelTest, All25ComputeKernelsLoadOnHardware) {
    std::string missing;
    EXPECT_TRUE(engine.pipeline().selfTestAllKernels(missing)) << "Missing: " << missing;
    EXPECT_EQ(D3D11Pipeline::allKernelNames().size(), 25u);
    std::cout << "[GPU] Adapter: " << engine.gpu().adapterName() << std::endl;
}

TEST_F(GpuKernelTest, ExecuteAll20KernelsWithNumericalSanity) {
    const int W = 64, H = 64;
    auto px = makeTestGradientImage(W, H);

    GpuTexture src, dst, depth, maskA, maskB;
    ASSERT_TRUE(engine.gpu().uploadRGBA32FToRGBA16F(W, H, px.data(), src));
    ASSERT_TRUE(engine.gpu().createTexture2D(W, H, DXGI_FORMAT_R16G16B16A16_FLOAT, true, true, dst));

    std::vector<float> depPx(W * H * 4);
    std::vector<float> mAPx(W * H * 4);
    std::vector<float> mBPx(W * H * 4);
    for (int y = 0; y < H; ++y) {
        for (int x = 0; x < W; ++x) {
            size_t i = (static_cast<size_t>(y) * W + x) * 4;
            float d = static_cast<float>(x) / (W - 1);
            depPx[i] = depPx[i + 1] = depPx[i + 2] = d; depPx[i + 3] = 1.0f;
            mAPx[i] = mAPx[i + 1] = mAPx[i + 2] = 0.6f; mAPx[i + 3] = 1.0f;
            mBPx[i] = mBPx[i + 1] = mBPx[i + 2] = 0.3f; mBPx[i + 3] = 1.0f;
        }
    }
    ASSERT_TRUE(engine.gpu().uploadRGBA32FToRGBA16F(W, H, depPx.data(), depth));
    ASSERT_TRUE(engine.gpu().uploadRGBA32FToRGBA16F(W, H, mAPx.data(), maskA));
    ASSERT_TRUE(engine.gpu().uploadRGBA32FToRGBA16F(W, H, mBPx.data(), maskB));

    auto checkFinite = [&](const GpuTexture& t, const char* name) -> std::vector<float> {
        std::vector<float> out;
        EXPECT_TRUE(engine.gpu().downloadTextureToRGBA32F(t, out)) << name;
        for (float v : out) {
            EXPECT_TRUE(std::isfinite(v)) << "NaN/Inf in " << name;
        }
        return out;
    };

    // 1. contrast_agx
    {
        ContrastAgXUniforms u{};
        u.contrast = 0.35f; u.rolloff = 0.7f;
        ASSERT_TRUE(engine.pipeline().dispatchContrastAgX(src, dst, u));
        auto out = checkFinite(dst, "contrast_agx");
        // Verify highlight rolloff compressed peak below input peak (1.42)
        float maxR = 0.0f;
        for (size_t i = 0; i < out.size(); i += 4) maxR = std::max(maxR, out[i]);
        EXPECT_LT(maxR, 1.38f);
    }

    // 2. local_tone_apply (uses gf_pack_logluma, gf_box_h, gf_box_v, gf_coeff)
    {
        ASSERT_TRUE(engine.pipeline().dispatchLocalTone(src, dst, -0.5f, 0.5f, 0.2f, -0.1f, 8.0f));
        checkFinite(dst, "local_tone_apply");
    }

    // 3. dehaze_apply (uses gf_pack_darkchannel, gf_box_h, gf_box_v, gf_coeff)
    {
        ASSERT_TRUE(engine.pipeline().dispatchDehaze(src, dst, 0.45f, 8.0f));
        checkFinite(dst, "dehaze_apply");
    }

    // 4. edge_detail_apply (uses gf_pack, gf_box_h, gf_box_v, gf_coeff)
    {
        ASSERT_TRUE(engine.pipeline().dispatchEdgeDetail(src, dst, 0.4f, 0.3f, 8.0f, 2.0f));
        checkFinite(dst, "edge_detail_apply");
    }

    // 5. gf_apply_mask
    {
        ASSERT_TRUE(engine.pipeline().dispatchRefineMask(src, maskA, dst, 4.0f, 0.002f));
        auto out = checkFinite(dst, "gf_apply_mask");
        EXPECT_NEAR(out[0], 0.6f, 0.1f);
    }

    // 6. curves_grading_apply
    {
        CurvesGradingUniforms u{};
        u.toneActive = 1; u.gradingActive = 1; u.blendK = 1.0f;
        u.shadowRGB = {0.3f, 0.5f, 0.8f, 0.5f};
        std::vector<float> luts(5 * 256);
        for (int c = 0; c < 5; ++c)
            for (int i = 0; i < 256; ++i)
                luts[c * 256 + i] = static_cast<float>(i) / 255.0f;
        ASSERT_TRUE(engine.pipeline().dispatchCurvesGrading(src, dst, u, luts.data()));
        checkFinite(dst, "curves_grading_apply");
    }

    // 7. oklch_color_apply (identity should stay very close to input)
    {
        OKLCHColorUniforms u{};
        std::vector<PointColorUniform> pts;
        ASSERT_TRUE(engine.pipeline().dispatchOKLCHColor(src, dst, u, pts));
        auto out = checkFinite(dst, "oklch_color_apply");
        for (size_t i = 0; i < 40; i += 4) {
            EXPECT_NEAR(out[i], px[i], 0.01f);
            EXPECT_NEAR(out[i + 1], px[i + 1], 0.01f);
            EXPECT_NEAR(out[i + 2], px[i + 2], 0.01f);
        }
    }

    // 8. film_grain_apply
    {
        FilmGrainUniforms u{};
        u.amount = 0.5f; u.size = 0.5f; u.roughness = 0.5f; u.aspect = 1.0f;
        u.fullWidth = static_cast<float>(W); u.fullHeight = static_cast<float>(H);
        ASSERT_TRUE(engine.pipeline().dispatchFilmGrain(src, dst, u));
        checkFinite(dst, "film_grain_apply");
    }

    // 9. mask_boolean_combine (Add=0.9, Sub=0.3, Intersect=0.18)
    {
        BoolMaskUniforms u{};
        u.mode = 0;
        ASSERT_TRUE(engine.pipeline().dispatchBoolMask(maskA, maskB, dst, u));
        auto addOut = checkFinite(dst, "mask_boolean_combine_add");
        EXPECT_NEAR(addOut[0], 0.9f, 0.01f);

        u.mode = 1;
        ASSERT_TRUE(engine.pipeline().dispatchBoolMask(maskA, maskB, dst, u));
        auto subOut = checkFinite(dst, "mask_boolean_combine_sub");
        EXPECT_NEAR(subOut[0], 0.3f, 0.01f);

        u.mode = 2;
        ASSERT_TRUE(engine.pipeline().dispatchBoolMask(maskA, maskB, dst, u));
        auto intOut = checkFinite(dst, "mask_boolean_combine_int");
        EXPECT_NEAR(intOut[0], 0.18f, 0.01f);
    }

    // 10. clipping_overlay
    {
        ASSERT_TRUE(engine.pipeline().dispatchClippingOverlay(src, dst));
        checkFinite(dst, "clipping_overlay");
    }

    // 11. bokeh_optical_apply
    {
        OpticalBokehUniforms u{};
        u.maxRadiusPx = 12.0f; u.focusDepth = 0.15f; u.focusRange = 0.15f; u.blades = 6;
        u.highlightBoost = 0.5f; u.catEye = 0.3f;
        u.fullWidth = static_cast<float>(W); u.fullHeight = static_cast<float>(H);
        ASSERT_TRUE(engine.pipeline().dispatchOpticalBokeh(src, depth, dst, u));
        checkFinite(dst, "bokeh_optical_apply");
    }

    // 12. depth_visualize_overlay
    {
        DepthVisUniforms u{};
        u.focusDepth = 0.5f; u.focusRange = 0.2f;
        ASSERT_TRUE(engine.pipeline().dispatchDepthVisualize(src, depth, dst, u));
        checkFinite(dst, "depth_visualize_overlay");
    }

    // 13. raw_denoise_apply
    {
        RawDenoiseUniforms u{};
        u.amount = 0.6f; u.detail = 0.5f; u.lumaSigma = 0.08f; u.chromaSigma = 0.12f; u.stepPx = 1.0f;
        ASSERT_TRUE(engine.pipeline().dispatchRawDenoise(src, dst, u));
        checkFinite(dst, "raw_denoise_apply");
    }

    // 14. super_res_enhance
    {
        SuperResUniforms u{};
        u.sharpen = 0.55f; u.edgePreserve = 0.85f;
        ASSERT_TRUE(engine.pipeline().dispatchSuperResEnhance(src, dst, u));
        checkFinite(dst, "super_res_enhance");
    }

    // 15. film_print (all 4 kernels: expose_density, blur_h, blur_v, develop_print) + texture pool reuse
    {
        FilmPrintProfile fp{};
        ASSERT_TRUE(FilmPrintProfile::resolve("cinePrint", 0.2, 0.4, 0.15, 0.25, fp));
        FilmPrintExposeUniforms expU{};
        FilmPrintDevelopUniforms devU{};
        float dirSigma = 1.0f;
        int dirRadius = 2;
        fp.buildUniforms(0.85, 0.5f, expU, devU, dirSigma, dirRadius);
        ASSERT_TRUE(engine.pipeline().dispatchFilmPrint(src, dst, expU, devU, dirSigma, dirRadius));
        checkFinite(dst, "film_print");
        EXPECT_GT(engine.gpu().pooledTextureCount(), 0u);
    }

    // 16. pre_lut_shaper (highlight protection compresses >1.0 highlights smoothly into [0,1])
    {
        ASSERT_TRUE(engine.pipeline().dispatchPreLutShaper(src, dst));
        auto out = checkFinite(dst, "pre_lut_shaper");
        float maxR = 0.0f;
        for (size_t i = 0; i < out.size(); i += 4) maxR = std::max(maxR, out[i]);
        EXPECT_LE(maxR, 1.005f);
    }
}

TEST(CapiRoundTripTest, CreateRenderHistogramAndExportPng) {
    std::string shaderDir = getShaderDir().string();
    PhosEngineHandle eng = phos_engine_create(shaderDir.c_str(), nullptr);
    ASSERT_NE(eng, nullptr);

    char report[512]{};
    EXPECT_EQ(phos_engine_self_test(eng, report, sizeof(report)), 0) << report;

    const int W = 32, H = 32;
    auto px = makeTestGradientImage(W, H);
    PhosImageHandle img = nullptr;
    ASSERT_EQ(phos_image_create_rgba32f(eng, W, H, px.data(), &img), 0);

    std::vector<float> out(W * H * 4);
    int ow = 0, oh = 0;
    char err[256]{};
    const char* json = R"({"exposure":0.5,"contrast":20,"highlightRolloff":50,"highlights":-20,"shadows":25,"clarity":15,"grain":10})";
    ASSERT_EQ(phos_render_readback_rgba32f(eng, img, json, 0, 0, &ow, &oh, out.data(), static_cast<int32_t>(out.size()), err, sizeof(err)), 0) << err;
    EXPECT_EQ(ow, W);
    EXPECT_EQ(oh, H);

    int32_t r[256]{}, g[256]{}, b[256]{}, l[256]{};
    ASSERT_EQ(phos_render_histogram(eng, img, json, r, g, b, l), 0);
    int totalL = 0;
    for (int v : l) totalL += v;
    EXPECT_GT(totalL, 0);

    auto outPng = (std::filesystem::temp_directory_path() / "phos_m1_test.png").string();
    ASSERT_EQ(phos_export_image(eng, img, json, "{}", nullptr, outPng.c_str(), err, sizeof(err)), 0) << err;
    EXPECT_TRUE(std::filesystem::exists(outPng));
    std::filesystem::remove(outPng);

    phos_image_release(img);
    phos_engine_destroy(eng);
}
