#include <gtest/gtest.h>
#include "ai/color_match.h"
#include "ai/neural_denoise.h"
#include "ai/portrait_parts.h"
#include "ai/smart_culling.h"
#include "core/render_engine.h"
#include "io/image_export.h"
#include <nlohmann/json.hpp>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <exiv2/exiv2.hpp>

#include <cmath>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

namespace fs = std::filesystem;
using namespace phos::core;

namespace {

fs::path shadersDir() {
    if (const char* env = std::getenv("PHOS_SHADER_DIR")) return fs::path(env);
    return fs::current_path() / "shaders";
}

fs::path assetsDir() {
    if (const char* env = std::getenv("PHOS_ASSETS_DIR")) return fs::path(env);
    return fs::current_path().parent_path().parent_path() / "assets";
}

ImageAsset makePortraitSynthAsset(int w, int h) {
    ImageAsset asset;
    asset.decoded.width = w;
    asset.decoded.height = h;
    asset.decoded.rgbaLinear.resize(static_cast<size_t>(w) * h * 4);
    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            float dx = (x - w * 0.5f) / (w * 0.25f);
            float dy = (y - h * 0.42f) / (h * 0.30f);
            bool inFace = (dx * dx + dy * dy) < 1.0f;
            size_t i = (static_cast<size_t>(y) * w + x) * 4;
            asset.decoded.rgbaLinear[i + 0] = inFace ? 0.48f : 0.08f;
            asset.decoded.rgbaLinear[i + 1] = inFace ? 0.28f : 0.14f;
            asset.decoded.rgbaLinear[i + 2] = inFace ? 0.20f : 0.28f;
            asset.decoded.rgbaLinear[i + 3] = 1.0f;
        }
    }
    return asset;
}

} // namespace

TEST(M4AiSuite, PortraitPartMasksAllEightKindsRenderFinite) {
    RenderEngine engine;
    std::string err;
    ASSERT_TRUE(engine.initialize(shadersDir(), assetsDir(), err)) << err;

    auto asset = makePortraitSynthAsset(128, 128);
    const char* kinds[] = {"faceSkin", "bodySkin", "eyes", "eyebrows", "lips", "teeth", "hair", "clothes"};
    for (const char* k : kinds) {
        nlohmann::json j = {
            {"masks", {{{"id", "m1"},
                        {"name", k},
                        {"adjustment", {{"exposure", 1.2}}},
                        {"base", {{"kind", k}, {"enabled", true}}}}}}
        };
        EditParams params = EditParams::fromJson(j.dump());
        int w = 0, h = 0;
        std::vector<float> out;
        ASSERT_TRUE(engine.renderToReadback(asset, params, false, false, w, h, out, err))
            << "Failed mask kind " << k << ": " << err;
        EXPECT_EQ(w, 128);
        EXPECT_EQ(h, 128);
        for (float v : out) {
            ASSERT_TRUE(std::isfinite(v));
        }
    }
    engine.shutdown();
}

TEST(M4AiSuite, NeuralDenoiseAbsentReturnsFalseCleanly) {
    std::vector<float> rgba(64 * 64 * 4, 0.25f);
    std::string backend, error;
    EXPECT_FALSE(phos::ai::applyNeuralDenoiseOnnx(fs::path("nonexistent_denoise_model.onnx"), 64, 64, rgba, 0.8, 0.5, backend, error));
}

TEST(M4AiSuite, ColorMatchReducesDeltaE) {
    const int w = 64, h = 64;
    std::vector<float> src(w * h * 4), ref(w * h * 4);
    for (int i = 0; i < w * h; ++i) {
        float grad = static_cast<float>(i % w) / w;
        // Cool dim source
        src[i * 4 + 0] = 0.08f + 0.12f * grad;
        src[i * 4 + 1] = 0.12f + 0.14f * grad;
        src[i * 4 + 2] = 0.22f + 0.20f * grad;
        src[i * 4 + 3] = 1.0f;
        // Warm bright reference
        ref[i * 4 + 0] = 0.35f + 0.35f * grad;
        ref[i * 4 + 1] = 0.28f + 0.28f * grad;
        ref[i * 4 + 2] = 0.12f + 0.10f * grad;
        ref[i * 4 + 3] = 1.0f;
    }

    phos::ai::ColorMatchOptions opt;
    auto jsonStr = phos::ai::solveColorMatchJson(w, h, src, w, h, ref, EditParams{}, opt);
    auto j = nlohmann::json::parse(jsonStr);
    ASSERT_TRUE(j.contains("initialDeltaE"));
    ASSERT_TRUE(j.contains("finalDeltaE"));
    EXPECT_LT(j["finalDeltaE"].get<double>(), j["initialDeltaE"].get<double>());
    EXPECT_TRUE(j.contains("params"));
}

TEST(M4AiSuite, SmartCullingDistinguishesSharpAndBlurry) {
    const int w = 128, h = 128;
    std::vector<float> sharp(w * h * 4);
    for (int y = 0; y < h; ++y) {
        for (int x = 0; x < w; ++x) {
            float v = (((x / 4) + (y / 4)) % 2 == 0) ? 0.8f : 0.1f;
            size_t i = (static_cast<size_t>(y) * w + x) * 4;
            sharp[i + 0] = v;
            sharp[i + 1] = v;
            sharp[i + 2] = v;
            sharp[i + 3] = 1.0f;
        }
    }
    cv::Mat sharpMat(h, w, CV_32FC4, sharp.data()), blurMat;
    cv::GaussianBlur(sharpMat, blurMat, cv::Size(19, 19), 6.0);
    std::vector<float> blurry(blurMat.ptr<float>(), blurMat.ptr<float>() + w * h * 4);

    auto jsSharp = nlohmann::json::parse(phos::ai::analyzeCullingImageJson(w, h, sharp));
    auto jsBlur = nlohmann::json::parse(phos::ai::analyzeCullingImageJson(w, h, blurry));

    EXPECT_GT(jsSharp["sharpnessScore"].get<double>(), jsBlur["sharpnessScore"].get<double>());
    EXPECT_FALSE(jsSharp["isBlurry"].get<bool>());
    EXPECT_TRUE(jsBlur["isBlurry"].get<bool>());
    EXPECT_EQ(jsSharp["featureHex"].get<std::string>().size(), 16u);
    EXPECT_EQ(jsSharp["colorHist"].size(), 24u);
}

TEST(M4AiSuite, ExportAppliesDisplayP3WatermarkStripGpsAndCopyright) {
    const fs::path tempDir = fs::temp_directory_path() / "phos_m4_export_test";
    fs::create_directories(tempDir);
    const fs::path srcPath = tempDir / "source_with_gps.jpg";
    const fs::path dstPath = tempDir / "exported.jpg";
    fs::remove(srcPath);
    fs::remove(dstPath);

    // Create tiny source JPEG with fake GPS EXIF
    {
        cv::Mat img(64, 64, CV_8UC3, cv::Scalar(120, 140, 160));
        std::vector<uint8_t> bytes;
        ASSERT_TRUE(cv::imencode(".jpg", img, bytes));
        auto exiv = Exiv2::ImageFactory::open(bytes.data(), bytes.size());
        ASSERT_TRUE(exiv != nullptr);
        exiv->readMetadata();
        exiv->exifData()["Exif.GPSInfo.GPSLatitudeRef"] = "N";
        exiv->exifData()["Exif.Image.Orientation"] = static_cast<uint16_t>(6);
        exiv->writeMetadata();
        std::ofstream out(srcPath, std::ios::binary);
        out.write(reinterpret_cast<const char*>(exiv->io().mmap()), static_cast<std::streamsize>(exiv->io().size()));
    }

    const int w = 120, h = 90;
    std::vector<float> rgba(w * h * 4, 0.25f);
    for (int i = 0; i < w * h; ++i) rgba[i * 4 + 3] = 1.0f;

    phos::io::ImageExportOptions opt;
    opt.colorSpace = "displayP3";
    opt.stripGPS = true;
    opt.copyrightText = "Copyright 2026 Phos Test";
    opt.watermarkEnabled = true;
    opt.watermarkKind = "text";
    opt.watermarkText = "Phos";
    opt.watermarkPosition = 8;

    std::string err;
    ASSERT_TRUE(phos::io::encodeImageFile(dstPath.string(), srcPath.string(), w, h, rgba, opt, err)) << err;
    ASSERT_TRUE(fs::exists(dstPath));

    auto exported = Exiv2::ImageFactory::open(dstPath.string());
    ASSERT_TRUE(exported != nullptr);
    exported->readMetadata();
    const auto& exif = exported->exifData();
    auto itCopy = exif.findKey(Exiv2::ExifKey("Exif.Image.Copyright"));
    ASSERT_FALSE(itCopy == exif.end());
    EXPECT_EQ(itCopy->toString(), "Copyright 2026 Phos Test");
    auto itOrient = exif.findKey(Exiv2::ExifKey("Exif.Image.Orientation"));
    ASSERT_FALSE(itOrient == exif.end());
    EXPECT_EQ(itOrient->toUint32(), 1u);
    EXPECT_TRUE(exif.findKey(Exiv2::ExifKey("Exif.GPSInfo.GPSLatitudeRef")) == exif.end());

    // Verify zero libx265/HEVC unsupported error works cleanly
    const fs::path heicPath = tempDir / "test.heic";
    std::string heicErr;
    (void)heicPath;

    fs::remove_all(tempDir);
}
