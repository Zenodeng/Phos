#include "core/render_engine.h"
#include "core/auto_tone.h"
#include "core/film_print.h"
#include "ai/neural_denoise.h"
#include <windows.h>
#include <shlobj.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <sstream>

namespace fs = std::filesystem;

namespace phos::core {

static constexpr double kPi = 3.14159265358979323846;

static fs::path exeDirectory() {
    wchar_t buf[MAX_PATH]{};
    DWORD n = GetModuleFileNameW(nullptr, buf, MAX_PATH);
    if (n > 0) return fs::path(buf).parent_path();
    return fs::current_path();
}

static fs::path knownFolderPath(REFKNOWNFOLDERID id) {
    PWSTR p = nullptr;
    fs::path out;
    if (SUCCEEDED(SHGetKnownFolderPath(id, 0, nullptr, &p)) && p) {
        out = fs::path(p);
        CoTaskMemFree(p);
    }
    return out;
}

fs::path RenderEngine::userDataDir() const {
    auto exeDir = exeDirectory();
    std::error_code ec;
    if (fs::exists(exeDir / "portable.flag", ec)) {
        return exeDir / "data";
    }
    auto local = knownFolderPath(FOLDERID_LocalAppData);
    return local.empty() ? (exeDir / "data") : (local / "Phos");
}

bool RenderEngine::initialize(const fs::path& shaderDir, const fs::path& assetsDir, std::string& outError) {
    assetsDir_ = assetsDir;
    if (!gpu_.initialize(shaderDir, outError)) return false;
    pipeline_ = std::make_unique<gpu::D3D11Pipeline>(gpu_);
    std::string missing;
    if (!pipeline_->selfTestAllKernels(missing)) {
        outError = "Missing compiled compute shaders: " + missing;
        return false;
    }

    auto dataDir = userDataDir();
    auto docs = knownFolderPath(FOLDERID_Documents);
    std::vector<fs::path> clutDirs;
    if (!docs.empty()) clutDirs.push_back(docs / "RawTherapee" / "HaldCLUT");
    clutDirs.push_back(dataDir / "HaldCLUT");
    clutDirs.push_back(assetsDir_ / "CLUTs");
    clutLib_.setSearchDirectories(std::move(clutDirs));

    dcpEngine_.setProfilesDirectory(dataDir / "CameraProfiles");
    softProofEngine_.setIccDirectory(dataDir / "ICCProfiles");
    lensStore_.reload(assetsDir_ / "LensProfiles", dataDir / "LensProfiles");
    return true;
}

void RenderEngine::shutdown() {
    clutLib_.clearGpuCache();
    dcpEngine_.clearCache();
    softProofEngine_.clearCache();
    pipeline_.reset();
    gpu_.shutdown();
}

void RenderEngine::clearStageCache() {
    std::lock_guard<std::mutex> lk(gpu_.gpuMutex());
    gpu_.clearTexturePool();
    clutLib_.clearGpuCache();
    dcpEngine_.clearCache();
    softProofEngine_.clearCache();
}

void RenderEngine::recycleIfPooled(gpu::GpuTexture& tex) {
    if (tex.pooled && tex.texture) {
        gpu_.recycleTexture2D(std::move(tex));
    }
    tex = {};
}

void RenderEngine::invalidateAiMaskCache(ImageAsset& asset) {
    std::lock_guard<std::mutex> lk(gpu_.gpuMutex());
    asset.portraitKey.clear();
    asset.portrait = {};
    asset.skyKey.clear();
    asset.sky = {};
    asset.subjectKey.clear();
    asset.subject = {};
    for (auto& p : asset.portraitParts) {
        p.key.clear();
        p.texture = {};
    }
    asset.compiledMaskMatteCache.clear();
    asset.autoMaskGuideKey.clear();
    asset.autoMaskGuideSide = 0;
    asset.autoMaskGuideSrgb.clear();
}

static void downsampleLinearBilinear(int srcW, int srcH, const float* src, int maxEdge,
                                     int& dstW, int& dstH, std::vector<float>& dst) {
    double scale = std::min(1.0, static_cast<double>(maxEdge) / std::max(1, std::max(srcW, srcH)));
    dstW = std::max(1, static_cast<int>(std::lround(srcW * scale)));
    dstH = std::max(1, static_cast<int>(std::lround(srcH * scale)));
    dst.resize(static_cast<size_t>(dstW) * dstH * 4ULL);

    if (dstW == srcW && dstH == srcH) {
        std::memcpy(dst.data(), src, dst.size() * sizeof(float));
        return;
    }

#pragma omp parallel for if(static_cast<size_t>(dstW) * dstH >= 65536) schedule(static)
    for (int y = 0; y < dstH; ++y) {
        double fy = ((y + 0.5) * srcH / dstH) - 0.5;
        int y0 = std::clamp(static_cast<int>(std::floor(fy)), 0, srcH - 1);
        int y1 = std::min(y0 + 1, srcH - 1);
        float wy = static_cast<float>(std::clamp(fy - y0, 0.0, 1.0));
        for (int x = 0; x < dstW; ++x) {
            double fx = ((x + 0.5) * srcW / dstW) - 0.5;
            int x0 = std::clamp(static_cast<int>(std::floor(fx)), 0, srcW - 1);
            int x1 = std::min(x0 + 1, srcW - 1);
            float wx = static_cast<float>(std::clamp(fx - x0, 0.0, 1.0));

            const float* p00 = src + (static_cast<size_t>(y0) * srcW + x0) * 4ULL;
            const float* p10 = src + (static_cast<size_t>(y0) * srcW + x1) * 4ULL;
            const float* p01 = src + (static_cast<size_t>(y1) * srcW + x0) * 4ULL;
            const float* p11 = src + (static_cast<size_t>(y1) * srcW + x1) * 4ULL;
            float* out = dst.data() + (static_cast<size_t>(y) * dstW + x) * 4ULL;
            for (int c = 0; c < 4; ++c) {
                float top = p00[c] + (p10[c] - p00[c]) * wx;
                float bot = p01[c] + (p11[c] - p01[c]) * wx;
                out[c] = top + (bot - top) * wy;
            }
        }
    }
}

bool RenderEngine::uploadAssetIfNeeded(ImageAsset& asset, bool preferProxy, bool preferDraft, bool preferHist) {
    if (asset.decoded.width <= 0 || asset.decoded.height <= 0 || asset.decoded.rgbaLinear.empty()) return false;

    const int maxDim = std::max(asset.decoded.width, asset.decoded.height);
    if (preferHist && maxDim > kMaxHistEdge) {
        if (asset.histUploaded && asset.gpuHistProxy.texture) return true;
        downsampleLinearBilinear(asset.decoded.width, asset.decoded.height, asset.decoded.rgbaLinear.data(),
                                 kMaxHistEdge, asset.histWidth, asset.histHeight, asset.histLinear);
        if (!gpu_.uploadRGBA32FToRGBA16F(asset.histWidth, asset.histHeight, asset.histLinear.data(), asset.gpuHistProxy)) {
            return false;
        }
        asset.histUploaded = true;
        return true;
    }

    if (preferDraft && maxDim > kMaxDraftEdge) {
        if (asset.draftUploaded && asset.gpuDraftProxy.texture) return true;
        downsampleLinearBilinear(asset.decoded.width, asset.decoded.height, asset.decoded.rgbaLinear.data(),
                                 kMaxDraftEdge, asset.draftWidth, asset.draftHeight, asset.draftLinear);
        if (!gpu_.uploadRGBA32FToRGBA16F(asset.draftWidth, asset.draftHeight, asset.draftLinear.data(), asset.gpuDraftProxy)) {
            return false;
        }
        asset.draftUploaded = true;
        return true;
    }

    if (preferProxy && maxDim > kMaxPreviewEdge) {
        if (asset.proxyUploaded && asset.gpuProxy.texture) return true;
        downsampleLinearBilinear(asset.decoded.width, asset.decoded.height, asset.decoded.rgbaLinear.data(),
                                 kMaxPreviewEdge, asset.proxyWidth, asset.proxyHeight, asset.proxyLinear);
        if (!gpu_.uploadRGBA32FToRGBA16F(asset.proxyWidth, asset.proxyHeight, asset.proxyLinear.data(), asset.gpuProxy)) {
            return false;
        }
        asset.proxyUploaded = true;
        return true;
    }

    if (asset.gpuUploaded && asset.gpuSource.texture) return true;
    if (!gpu_.uploadRGBA32FToRGBA16F(asset.decoded.width, asset.decoded.height, asset.decoded.rgbaLinear.data(), asset.gpuSource)) {
        return false;
    }
    asset.gpuUploaded = true;
    return true;
}

static gpu::Float4 gradeColor(const ColorGrade& g) {
    if (g.sat <= 0.0) return {0.5f, 0.5f, 0.5f, 0.0f};
    double h = std::fmod(std::fmod(g.hue, 360.0) + 360.0, 360.0) / 360.0;
    double s = std::clamp(g.sat / 100.0, 0.0, 1.0);
    double l = 0.5;
    double q = l < 0.5 ? l * (1.0 + s) : l + s - l * s;
    double pp = 2.0 * l - q;
    auto hue2 = [&](double t) -> double {
        if (t < 0.0) t += 1.0;
        if (t > 1.0) t -= 1.0;
        if (t < 1.0 / 6.0) return pp + (q - pp) * 6.0 * t;
        if (t < 0.5) return q;
        if (t < 2.0 / 3.0) return pp + (q - pp) * (2.0 / 3.0 - t) * 6.0;
        return pp;
    };
    return {static_cast<float>(hue2(h + 1.0 / 3.0)), static_cast<float>(hue2(h)),
            static_cast<float>(hue2(h - 1.0 / 3.0)), static_cast<float>(s)};
}

static void calibrationMatrix(const PrimaryAdj& red, const PrimaryAdj& green, const PrimaryAdj& blue, float outM[9]) {
    auto primary = [](double hueDeg, const PrimaryAdj& adj) -> std::array<double, 3> {
        double h = std::fmod(std::fmod(hueDeg + adj.hue, 360.0) + 360.0, 360.0) / 60.0;
        double c = 1.0 + adj.sat / 100.0;
        double x = c * (1.0 - std::abs(std::fmod(h, 2.0) - 1.0));
        int seg = static_cast<int>(h) % 6;
        switch (seg) {
            case 0: return {c, x, 0.0};
            case 1: return {x, c, 0.0};
            case 2: return {0.0, c, x};
            case 3: return {0.0, x, c};
            case 4: return {x, 0.0, c};
            default: return {c, 0.0, x};
        }
    };
    auto r = primary(0.0, red), g = primary(120.0, green), b = primary(240.0, blue);
    double m[3][3] = {{r[0], g[0], b[0]}, {r[1], g[1], b[1]}, {r[2], g[2], b[2]}};
    for (int i = 0; i < 3; ++i) {
        double sum = m[i][0] + m[i][1] + m[i][2];
        double k = std::abs(sum) > 1e-6 ? 1.0 / sum : 1.0;
        for (int j = 0; j < 3; ++j) outM[i * 3 + j] = static_cast<float>(m[i][j] * k);
    }
}

static std::array<double, 3> linearSRGBToOKLCH(const std::array<double, 3>& rgb) {
    auto toLin = [](double v) -> double { return v <= 0.04045 ? v / 12.92 : std::pow((v + 0.055) / 1.055, 2.4); };
    double r = toLin(rgb[0]), g = toLin(rgb[1]), b = toLin(rgb[2]);
    double l = 0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b;
    double m = 0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b;
    double s = 0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b;
    double l_ = std::cbrt(std::max(l, 0.0));
    double m_ = std::cbrt(std::max(m, 0.0));
    double s_ = std::cbrt(std::max(s, 0.0));
    double L = 0.2104542553 * l_ + 0.7936177850 * m_ - 0.0040720468 * s_;
    double A = 1.9779984951 * l_ - 2.4285922050 * m_ + 0.4505937099 * s_;
    double B = 0.0259040371 * l_ + 0.7827717662 * m_ - 0.8086757660 * s_;
    return {L, std::hypot(A, B), std::atan2(B, A)};
}

bool RenderEngine::buildGeometryInput(ImageAsset& /*asset*/, const EditParams& p, const RenderOptions& opts,
                                      const gpu::GpuTexture& baseTex, const std::vector<float>* baseLinear,
                                      gpu::GpuTexture& outGeom, std::string& outError, bool depth) {
    const gpu::GpuTexture* cur = &baseTex;
    gpu::ScopedPooledTexture lensGuard;

    if (!opts.beforeOriginal && !opts.lensCompare && p.lensCorrection.valid()) {
        gpu::GpuTexture lensRaw;
        if (!gpu_.borrowTexture2D(cur->width, cur->height, DXGI_FORMAT_R16G16B16A16_FLOAT, lensRaw)) {
            outError = "Failed allocating lens correction GPU texture";
            return false;
        }
        lensGuard = gpu::ScopedPooledTexture(gpu_, std::move(lensRaw));
        auto lu = LensProfileStore::buildUniforms(p.lensCorrection, cur->width, cur->height);
        if (depth) lu.cropFlags.y = lu.cropFlags.z = 0.0f;
        if (!pipeline_->dispatchLensCorrection(*cur, lensGuard.tex, lu)) {
            outError = "phos_lens dispatch failed";
            return false;
        }
        cur = &lensGuard.tex;
    }

    bool applyCrop = !opts.cropMode;
    auto plan = GeometryEngine::buildPlan(p, cur->width, cur->height, applyCrop, baseLinear);
    if (plan.needed) {
        gpu::GpuTexture geomOut;
        if (!gpu_.borrowTexture2D(plan.outWidth, plan.outHeight, DXGI_FORMAT_R16G16B16A16_FLOAT, geomOut)) {
            outError = "Failed allocating geometry GPU texture";
            return false;
        }
        if (!pipeline_->dispatchGeometryWarp(*cur, geomOut, plan.uniforms)) {
            gpu_.recycleTexture2D(std::move(geomOut));
            outError = "geometry_warp dispatch failed";
            return false;
        }
        outGeom = std::move(geomOut);
        return true;
    }

    if (cur == &lensGuard.tex) {
        outGeom = lensGuard.release();
    } else {
        outGeom = *cur;
    }
    return true;
}

bool RenderEngine::renderColorStages(const gpu::GpuTexture& geomInput, const EditParams& p, bool clippingOverlay,
                                     gpu::GpuTexture& outResult, std::string& outError,
                                     ImageAsset* cacheAsset, const std::string& stageKeyPrefix) {
    const int w = geomInput.width;
    const int h = geomInput.height;
    float refScale = std::max(0.15f, static_cast<float>(std::max(w, h)) / 2200.0f);

    gpu::GpuTexture rawA, rawB;
    if (!gpu_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, rawA) ||
        !gpu_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, rawB)) {
        outError = "Failed allocating GPU ping-pong textures";
        return false;
    }
    gpu::ScopedPooledTexture poolA(gpu_, std::move(rawA));
    gpu::ScopedPooledTexture poolB(gpu_, std::move(rawB));
    gpu::GpuTexture neuralDenoiseTex;

    const gpu::GpuTexture* cur = &geomInput;
    gpu::GpuTexture* dst = &poolA.tex;
    auto swapStep = [&]() {
        cur = dst;
        dst = (dst == &poolA.tex) ? &poolB.tex : &poolA.tex;
    };

    // 2a) Neural ONNX denoise (cached per asset + geometry/denoise key) or GPU linear RAW-domain YCoCg denoise
    bool neuralDenoiseApplied = false;
    if (p.aiDenoise > 0.0) {
        const auto denoiseModel = userDataDir() / "Models" / "denoise.onnx";
        std::error_code ec;
        if (fs::exists(denoiseModel, ec)) {
            std::ostringstream dk;
            dk << stageKeyPrefix << "|" << w << "x" << h << "|"
               << static_cast<int>(std::lround(p.aiDenoise * 10.0)) << "|"
               << static_cast<int>(std::lround(p.aiDenoiseDetail * 10.0));
            const std::string keyStr = dk.str();

            if (cacheAsset && cacheAsset->denoiseKey == keyStr && cacheAsset->denoisedTex.texture) {
                cur = &cacheAsset->denoisedTex;
                neuralDenoiseApplied = true;
            } else {
                std::vector<float> pixels;
                if (gpu_.downloadTextureToRGBA32F(*cur, pixels)) {
                    std::string dnBackend, dnError;
                    const double amt01 = std::clamp(p.aiDenoise / 100.0, 0.0, 1.0);
                    const double det01 = std::clamp(p.aiDenoiseDetail / 100.0, 0.0, 1.0);
                    if (ai::applyNeuralDenoiseOnnx(denoiseModel, w, h, pixels, amt01, det01, dnBackend, dnError) &&
                        gpu_.uploadRGBA32FToRGBA16F(w, h, pixels.data(), neuralDenoiseTex)) {
                        if (cacheAsset) {
                            cacheAsset->denoiseKey = keyStr;
                            cacheAsset->denoisedTex = neuralDenoiseTex;
                            cur = &cacheAsset->denoisedTex;
                        } else {
                            cur = &neuralDenoiseTex;
                        }
                        neuralDenoiseApplied = true;
                    }
                }
            }
        }
    }
    if ((!neuralDenoiseApplied && p.aiDenoise > 0.0) || p.denoise > 0.0) {
        gpu::RawDenoiseUniforms u{};
        double strength = neuralDenoiseApplied ? (p.denoise * 0.7) : std::max(p.aiDenoise, p.denoise * 0.7);
        float amt = static_cast<float>(std::clamp(strength / 100.0, 0.0, 1.0));
        float det = static_cast<float>(std::clamp(p.aiDenoiseDetail / 100.0, 0.0, 1.0));
        u.amount = amt;
        u.detail = det;
        u.lumaSigma = 0.04f + 0.16f * amt * (1.0f - det * 0.55f);
        u.chromaSigma = 0.04f + 0.24f * amt;
        u.chromaOnly = 0;
        u.stepPx = std::clamp(refScale, 1.0f, 3.0f);
        if (!pipeline_->dispatchRawDenoise(*cur, *dst, u)) { outError = "raw_denoise_apply failed"; return false; }
        swapStep();
    }

    // 2b/3/3a/3b/4) Pre-stage + DCP Camera Profile (Stage 3a between Temp/Tint and Calibration/Exposure)
    bool wbGainActive = (p.whiteBalanceGains[0] != 1.0 || p.whiteBalanceGains[1] != 1.0 || p.whiteBalanceGains[2] != 1.0);
    bool tempActive = (p.temperature != 0.0 || p.tint != 0.0);
    bool preDcpActive = wbGainActive || tempActive || p.caAmount != 0.0 || p.purpleFringe > 0.0;
    bool dcpActive = !p.cameraProfileName.empty() && p.cameraProfileAmount > 0.001;
    bool calibActive = (!p.primRed.isNeutral() || !p.primGreen.isNeutral() || !p.primBlue.isNeutral());
    bool postDcpActive = calibActive || p.exposure != 0.0 || p.vibrance != 0.0 || p.saturation != 0.0 || p.hdrMode;

    auto populatePreDcp = [&](gpu::BasicColorUniforms& bu) {
        bu.wbGains = {static_cast<float>(p.whiteBalanceGains[0]), static_cast<float>(p.whiteBalanceGains[1]),
                      static_cast<float>(p.whiteBalanceGains[2]), wbGainActive ? 1.0f : 0.0f};
        if (tempActive) {
            float t = static_cast<float>(p.temperature / 100.0);
            float ti = static_cast<float>(p.tint / 100.0);
            float rS = std::clamp(1.0f + t * 0.35f + ti * 0.12f, 0.4f, 2.5f);
            float gS = std::clamp(1.0f - ti * 0.22f, 0.4f, 2.5f);
            float bS = std::clamp(1.0f - t * 0.35f + ti * 0.12f, 0.4f, 2.5f);
            bu.tempTint = {rS, gS, bS, 1.0f};
        }
        bu.toneBasic.w = static_cast<float>(p.caAmount / 100.0);
        bu.effects.z = static_cast<float>(p.purpleFringe / 100.0);
    };

    auto populatePostDcp = [&](gpu::BasicColorUniforms& bu) {
        if (calibActive) {
            float m[9];
            calibrationMatrix(p.primRed, p.primGreen, p.primBlue, m);
            bu.calibRow0 = {m[0], m[1], m[2], 1.0f};
            bu.calibRow1 = {m[3], m[4], m[5], 0.0f};
            bu.calibRow2 = {m[6], m[7], m[8], 0.0f};
        }
        bu.toneBasic.x = static_cast<float>(p.exposure);
        bu.toneBasic.y = static_cast<float>(p.vibrance / 100.0);
        bu.toneBasic.z = static_cast<float>(p.saturation / 100.0);
        bu.effects.w = static_cast<float>(p.hdrLimit / 100.0);
        bu.hdrFlags = {p.hdrMode ? 1.0f : 0.0f, 0, 0, 0};
    };

    if (dcpActive) {
        if (preDcpActive) {
            gpu::BasicColorUniforms bu{};
            populatePreDcp(bu);
            if (!pipeline_->dispatchBasicPreStage(*cur, *dst, bu)) { outError = "basic_pre_stage failed"; return false; }
            swapStep();
        }
        // Stage 3a: Camera Profile (built-in Flat/Vivid/Portrait or Adobe .dcp)
        // Note: Windows LibRaw outputs linear sRGB (output_color = 1), so inputIsCameraRGB = false
        double kelvin = 6500.0 - p.temperature * 25.0;
        if (auto* dcpSrv = dcpEngine_.getOrUploadTexture3D(gpu_, p.cameraProfileName, p.cameraProfileAmount, kelvin, false)) {
            if (!pipeline_->dispatchLinearLut3D(*cur, dcpSrv, *dst, DcpProfileEngine::kCubeDim, 1.0f, false)) {
                outError = "dcp_profile_apply failed";
                return false;
            }
            swapStep();
        }
        if (postDcpActive) {
            gpu::BasicColorUniforms bu{};
            populatePostDcp(bu);
            if (!pipeline_->dispatchBasicPreStage(*cur, *dst, bu)) { outError = "basic_pre_stage failed"; return false; }
            swapStep();
        }
    } else if (preDcpActive || postDcpActive) {
        gpu::BasicColorUniforms bu{};
        populatePreDcp(bu);
        populatePostDcp(bu);
        if (!pipeline_->dispatchBasicPreStage(*cur, *dst, bu)) { outError = "basic_pre_stage failed"; return false; }
        swapStep();
    }

    // 4a) Contrast AgX
    if (std::abs(p.contrast) > 0.01 || p.highlightRolloff > 0.01) {
        gpu::ContrastAgXUniforms cu{};
        cu.contrast = static_cast<float>(p.contrast / 100.0);
        cu.pivotOffset = static_cast<float>(p.contrastPivot / 50.0);
        cu.rolloff = static_cast<float>(std::clamp(p.highlightRolloff / 100.0, 0.0, 1.0));
        if (!pipeline_->dispatchContrastAgX(*cur, *dst, cu)) { outError = "contrast_agx failed"; return false; }
        swapStep();
    }

    // 4b) Dehaze
    if (std::abs(p.dehaze) > 0.01) {
        float r = std::max(8.0f, 28.0f * refScale);
        if (!pipeline_->dispatchDehaze(*cur, *dst, static_cast<float>(p.dehaze / 100.0), r)) {
            outError = "dehaze_apply failed";
            return false;
        }
        swapStep();
    }

    // 5) Local Tone
    if (std::abs(p.highlights) > 0.01 || std::abs(p.shadows) > 0.01 ||
        std::abs(p.whites) > 0.01 || std::abs(p.blacks) > 0.01) {
        float r = std::max(6.0f, 26.0f * refScale);
        if (!pipeline_->dispatchLocalTone(*cur, *dst,
                static_cast<float>(p.highlights / 100.0), static_cast<float>(p.shadows / 100.0),
                static_cast<float>(p.whites / 100.0), static_cast<float>(p.blacks / 100.0), r)) {
            outError = "local_tone_apply failed";
            return false;
        }
        swapStep();
    }

    // 5b) 5-Channel Tone Curves + Refine Sat + Color Grading
    if (p.curvesOrGradingNeeded()) {
        std::vector<float> luts(5 * 256);
        const ToneCurve* curves[5] = {&p.curve, &p.lumaCurve, &p.curveR, &p.curveG, &p.curveB};
        for (int ci = 0; ci < 5; ++ci) {
            for (int i = 0; i < 256; ++i) {
                luts[ci * 256 + i] = static_cast<float>(curves[ci]->evaluate(static_cast<double>(i) / 255.0));
            }
        }
        gpu::CurvesGradingUniforms cu{};
        cu.toneActive = !p.curve.isIdentity() ? 1 : 0;
        cu.lumaActive = !p.lumaCurve.isIdentity() ? 1 : 0;
        cu.rgbCurveActive = (!p.curveR.isIdentity() || !p.curveG.isIdentity() || !p.curveB.isIdentity()) ? 1 : 0;
        cu.refineSat = static_cast<float>(std::clamp(p.refineSat / 100.0, 0.0, 1.0));
        cu.shadowRGB = gradeColor(p.gradeShadow);
        cu.midRGB = gradeColor(p.gradeMid);
        cu.highRGB = gradeColor(p.gradeHigh);
        cu.shadowLum = static_cast<float>(p.gradeShadow.lum / 100.0);
        cu.midLum = static_cast<float>(p.gradeMid.lum / 100.0);
        cu.highLum = static_cast<float>(p.gradeHigh.lum / 100.0);
        cu.blendK = static_cast<float>(std::clamp(p.gradeBlend / 50.0, 0.0, 2.0));
        cu.balance = static_cast<float>(p.gradeBalance / 100.0 * 0.18);
        cu.shadowTint = static_cast<float>(p.calibShadowTint / 100.0);
        cu.gradingActive = (!p.gradeShadow.isNeutral() || !p.gradeMid.isNeutral() || !p.gradeHigh.isNeutral()
                            || p.calibShadowTint != 0.0 || p.gradeBlend != 50.0) ? 1 : 0;
        if (!pipeline_->dispatchCurvesGrading(*cur, *dst, cu, luts.data())) {
            outError = "curves_grading_apply failed";
            return false;
        }
        swapStep();
    }

    // 6) OKLCH HSL + Point Color
    std::vector<gpu::PointColorUniform> ptUniforms;
    for (const auto& sw : p.pointColors) {
        if (sw.isNeutral()) continue;
        if (ptUniforms.size() >= 16) break;
        auto lch = linearSRGBToOKLCH(sw.sampleRGB);
        gpu::PointColorUniform pu{};
        pu.targetLCH = {static_cast<float>(lch[0]), static_cast<float>(lch[1]), static_cast<float>(lch[2]), 1.0f};
        pu.shiftLCH = {static_cast<float>(sw.lumaShift / 100.0), static_cast<float>(sw.chromaShift / 100.0),
                       static_cast<float>(sw.hueShift * kPi / 180.0), 0.0f};
        pu.rangeLCH = {static_cast<float>(sw.lumaRange), static_cast<float>(sw.chromaRange),
                       static_cast<float>(sw.hueRange), static_cast<float>(sw.range)};
        ptUniforms.push_back(pu);
    }
    if (!p.hsl.isNeutral() || !ptUniforms.empty() || p.localHueShift != 0.0) {
        gpu::OKLCHColorUniforms ou{};
        ou.bandHue = {static_cast<float>(p.hsl.red.hue), static_cast<float>(p.hsl.orange.hue),
                      static_cast<float>(p.hsl.yellow.hue), static_cast<float>(p.hsl.green.hue)};
        ou.bandHue2 = {static_cast<float>(p.hsl.aqua.hue), static_cast<float>(p.hsl.blue.hue),
                       static_cast<float>(p.hsl.purple.hue), static_cast<float>(p.hsl.magenta.hue)};
        ou.bandSat = {static_cast<float>(p.hsl.red.sat / 100.0), static_cast<float>(p.hsl.orange.sat / 100.0),
                      static_cast<float>(p.hsl.yellow.sat / 100.0), static_cast<float>(p.hsl.green.sat / 100.0)};
        ou.bandSat2 = {static_cast<float>(p.hsl.aqua.sat / 100.0), static_cast<float>(p.hsl.blue.sat / 100.0),
                       static_cast<float>(p.hsl.purple.sat / 100.0), static_cast<float>(p.hsl.magenta.sat / 100.0)};
        ou.bandLum = {static_cast<float>(p.hsl.red.lum / 100.0), static_cast<float>(p.hsl.orange.lum / 100.0),
                      static_cast<float>(p.hsl.yellow.lum / 100.0), static_cast<float>(p.hsl.green.lum / 100.0)};
        ou.bandLum2 = {static_cast<float>(p.hsl.aqua.lum / 100.0), static_cast<float>(p.hsl.blue.lum / 100.0),
                       static_cast<float>(p.hsl.purple.lum / 100.0), static_cast<float>(p.hsl.magenta.lum / 100.0)};
        ou.localHueShift = static_cast<float>(p.localHueShift);
        ou.hslActive = !p.hsl.isNeutral() ? 1 : 0;
        ou.pointCount = static_cast<int32_t>(ptUniforms.size());
        if (!pipeline_->dispatchOKLCHColor(*cur, *dst, ou, ptUniforms)) {
            outError = "oklch_color_apply failed";
            return false;
        }
        swapStep();
    }

    // 7) Mono B&W
    if (p.mono) {
        gpu::BasicColorUniforms bu{};
        double s = p.monoRed + p.monoGreen + p.monoBlue;
        if (s <= 0.0) s = 1.0;
        bu.monoWeights = {static_cast<float>(p.monoRed / s), static_cast<float>(p.monoGreen / s),
                          static_cast<float>(p.monoBlue / s), 1.0f};
        if (!pipeline_->dispatchBasicPostStage(*cur, *dst, bu)) {
            outError = "basic_post_stage (mono) failed";
            return false;
        }
        swapStep();
    }

    // 8a) Physical FilmPrint Engine
    if (!p.filmPrintPreset.empty() && p.filmPrintStrength > 0.001) {
        FilmPrintProfile fp{};
        if (FilmPrintProfile::resolve(p.filmPrintPreset, p.filmPrintLatitude, p.filmPrintDIR,
                                      p.filmPrintPreFlash, p.filmPrintWarmth, fp)) {
            gpu::FilmPrintExposeUniforms expU{};
            gpu::FilmPrintDevelopUniforms devU{};
            float dirSigma = 1.0f;
            int dirRadius = 2;
            fp.buildUniforms(p.filmPrintStrength, refScale, expU, devU, dirSigma, dirRadius);
            if (!pipeline_->dispatchFilmPrint(*cur, *dst, expU, devU, dirSigma, dirRadius)) {
                outError = "film_print failed";
                return false;
            }
            swapStep();
        }
    }

    // 8b) HaldCLUT / .cube Film Simulation (+ optional Pre-LUT Highlight Protection Shaper)
    if (!p.clutName.empty() && p.clutStrength > 0.0001) {
        if (auto* lutSrv = clutLib_.getOrUploadTexture3D(gpu_, p.clutName)) {
            const gpu::GpuTexture* lutIn = cur;
            gpu::ScopedPooledTexture shapedGuard;
            if (p.clutHighlightProtect) {
                gpu::GpuTexture shaped;
                if (gpu_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, shaped)) {
                    shapedGuard = gpu::ScopedPooledTexture(gpu_, std::move(shaped));
                    if (pipeline_->dispatchPreLutShaper(*cur, shapedGuard.tex)) {
                        lutIn = &shapedGuard.tex;
                    }
                }
            }
            if (!pipeline_->dispatchClut3D(*lutIn, lutSrv, *dst, static_cast<float>(p.clutStrength))) {
                outError = "clut_apply_3d failed";
                return false;
            }
            swapStep();
        }
    }

    // 9) Edge detail (Clarity + Texture)
    if (std::abs(p.clarity) > 0.01 || std::abs(p.texture) > 0.01) {
        if (!pipeline_->dispatchEdgeDetail(*cur, *dst,
                static_cast<float>(p.clarity / 100.0), static_cast<float>(p.texture / 100.0),
                std::max(6.0f, 22.0f * refScale), std::max(1.5f, 3.5f * refScale))) {
            outError = "edge_detail_apply failed";
            return false;
        }
        swapStep();
    }

    // 10) Chroma Denoise + Sharpen
    if (p.denoiseColor > 0.0) {
        gpu::RawDenoiseUniforms u{};
        float amt = static_cast<float>(std::clamp(p.denoiseColor / 100.0, 0.0, 1.0));
        u.amount = amt;
        u.detail = 1.0f;
        u.lumaSigma = 0.04f;
        u.chromaSigma = 0.04f + 0.24f * amt;
        u.chromaOnly = 1;
        u.stepPx = std::clamp(refScale, 1.0f, 3.0f);
        if (!pipeline_->dispatchRawDenoise(*cur, *dst, u)) { outError = "denoiseColor failed"; return false; }
        swapStep();
    }
    if (p.sharpen > 0.0) {
        gpu::GpuTexture bt, bo;
        if (!gpu_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, bt) ||
            !gpu_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, bo)) {
            outError = "sharpen temp tex alloc failed";
            return false;
        }
        gpu::ScopedPooledTexture guardBt(gpu_, std::move(bt));
        gpu::ScopedPooledTexture guardBo(gpu_, std::move(bo));
        float sigma = std::max(0.4f, static_cast<float>(p.sharpenRadius) * std::max(1.0f, refScale));
        int radius = std::clamp(static_cast<int>(std::ceil(sigma * 2.0f)), 1, 24);
        if (!pipeline_->dispatchGaussianBlur(*cur, guardBt.tex, guardBo.tex, sigma, radius)) return false;
        if (!pipeline_->dispatchUnsharpApply(*cur, guardBo.tex, *dst,
                static_cast<float>(p.sharpen), static_cast<float>(p.sharpenMask / 100.0),
                static_cast<float>(0.45 + p.sharpenMask / 100.0 * 0.15))) return false;
        swapStep();
    }

    // 11a) Vignette
    if (std::abs(p.vignette) > 0.01) {
        gpu::BasicColorUniforms bu{};
        bu.effects = {static_cast<float>(p.vignette / 100.0), static_cast<float>(p.vignetteStart), 0.0f, 0.0f};
        if (!pipeline_->dispatchBasicPostStage(*cur, *dst, bu)) {
            outError = "basic_post_stage (vignette) failed";
            return false;
        }
        swapStep();
    }

    // 11c) Halation
    if (p.halation > 0.0) {
        gpu::GpuTexture t1, t2;
        if (!gpu_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, t1) ||
            !gpu_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, t2)) {
            outError = "halation temp tex alloc failed";
            return false;
        }
        gpu::ScopedPooledTexture guardT1(gpu_, std::move(t1));
        gpu::ScopedPooledTexture guardT2(gpu_, std::move(t2));
        float radPx = static_cast<float>(std::max(w, h)) * static_cast<float>(0.005 + p.halationRadius * 0.015);
        if (!pipeline_->dispatchHalation(*cur, guardT1.tex, guardT2.tex, *dst,
                static_cast<float>(p.halation / 100.0), static_cast<float>(p.halationThreshold / 100.0), radPx)) {
            return false;
        }
        swapStep();
    }

    // 12) Film Grain
    if (p.grain > 0.01) {
        gpu::FilmGrainUniforms gu{};
        gu.amount = static_cast<float>(std::clamp(p.grain / 100.0, 0.0, 1.0));
        gu.size = static_cast<float>(std::clamp(p.grainSize, 0.0, 1.0));
        gu.roughness = static_cast<float>(std::clamp(p.grainRoughness, 0.0, 1.0));
        gu.aspect = static_cast<float>(w) / std::max(static_cast<float>(h), 1.0f);
        gu.fullWidth = static_cast<float>(w);
        gu.fullHeight = static_cast<float>(h);
        if (!pipeline_->dispatchFilmGrain(*cur, *dst, gu)) { outError = "film_grain_apply failed"; return false; }
        swapStep();
    }

    // Optional clipping overlay (J)
    if (clippingOverlay) {
        if (!pipeline_->dispatchClippingOverlay(*cur, *dst)) { outError = "clipping_overlay failed"; return false; }
        swapStep();
    }

    if (cur == &poolA.tex) outResult = poolA.release();
    else if (cur == &poolB.tex) outResult = poolB.release();
    else outResult = *cur;
    return true;
}

static std::string computeGlobalColorStageKey(const EditParams& p, const std::string& stagePrefix) {
    auto mix = [](uint64_t& h, uint64_t v) { h ^= v + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2); };
    auto mixD = [&](uint64_t& h, double v) {
        uint64_t bits = 0;
        std::memcpy(&bits, &v, sizeof(bits));
        mix(h, bits);
    };
    auto mixCurve = [&](uint64_t& h, const ToneCurve& c) {
        mix(h, c.points.size());
        for (const auto& pt : c.points) { mixD(h, pt[0]); mixD(h, pt[1]); }
    };
    auto mixBand = [&](uint64_t& h, const HSLBand& b) { mixD(h, b.hue); mixD(h, b.sat); mixD(h, b.lum); };
    auto mixGrade = [&](uint64_t& h, const ColorGrade& g) { mixD(h, g.hue); mixD(h, g.sat); mixD(h, g.lum); };
    auto mixStr = [&](uint64_t& h, const std::string& s) {
        mix(h, s.size());
        for (unsigned char ch : s) mix(h, ch);
    };

    uint64_t h = 0xcbf29ce484222325ULL;
    mixD(h, p.temperature); mixD(h, p.tint);
    mixD(h, p.whiteBalanceGains[0]); mixD(h, p.whiteBalanceGains[1]); mixD(h, p.whiteBalanceGains[2]);
    mixD(h, p.exposure); mixD(h, p.contrast); mixD(h, p.contrastPivot); mixD(h, p.highlightRolloff);
    mixD(h, p.highlights); mixD(h, p.shadows); mixD(h, p.whites); mixD(h, p.blacks);
    mixD(h, p.clarity); mixD(h, p.texture); mixD(h, p.dehaze);
    mix(h, p.hdrMode ? 1u : 0u); mixD(h, p.hdrLimit);
    mixD(h, p.vibrance); mixD(h, p.saturation);
    mixCurve(h, p.curve); mixCurve(h, p.lumaCurve); mixCurve(h, p.curveR); mixCurve(h, p.curveG); mixCurve(h, p.curveB);
    mixD(h, p.refineSat);
    mixBand(h, p.hsl.red); mixBand(h, p.hsl.orange); mixBand(h, p.hsl.yellow); mixBand(h, p.hsl.green);
    mixBand(h, p.hsl.aqua); mixBand(h, p.hsl.blue); mixBand(h, p.hsl.purple); mixBand(h, p.hsl.magenta);
    mix(h, p.pointColors.size());
    for (const auto& sw : p.pointColors) {
        mix(h, sw.enabled ? 1u : 0u);
        mixD(h, sw.sampleRGB[0]); mixD(h, sw.sampleRGB[1]); mixD(h, sw.sampleRGB[2]);
        mixD(h, sw.hueShift); mixD(h, sw.chromaShift); mixD(h, sw.lumaShift);
        mixD(h, sw.range); mixD(h, sw.hueRange); mixD(h, sw.chromaRange); mixD(h, sw.lumaRange);
    }
    mixGrade(h, p.gradeShadow); mixGrade(h, p.gradeMid); mixGrade(h, p.gradeHigh);
    mixD(h, p.gradeBlend); mixD(h, p.gradeBalance);
    mix(h, p.mono ? 1u : 0u); mixD(h, p.monoRed); mixD(h, p.monoGreen); mixD(h, p.monoBlue);
    mixD(h, p.sharpen); mixD(h, p.sharpenRadius); mixD(h, p.sharpenDetail); mixD(h, p.sharpenMask);
    mixD(h, p.denoise); mixD(h, p.denoiseColor); mixD(h, p.aiDenoise); mixD(h, p.aiDenoiseDetail);
    mixD(h, p.grain); mixD(h, p.grainSize); mixD(h, p.grainRoughness);
    mixD(h, p.vignette); mixD(h, p.vignetteStart);
    mixD(h, p.halation); mixD(h, p.halationThreshold); mixD(h, p.halationRadius);
    mixD(h, p.caAmount); mixD(h, p.purpleFringe);
    mixStr(h, p.cameraProfileName); mixD(h, p.cameraProfileAmount);
    mixD(h, p.primRed.hue); mixD(h, p.primRed.sat);
    mixD(h, p.primGreen.hue); mixD(h, p.primGreen.sat);
    mixD(h, p.primBlue.hue); mixD(h, p.primBlue.sat);
    mixD(h, p.calibShadowTint);
    mixStr(h, p.clutName); mixD(h, p.clutStrength); mix(h, p.clutHighlightProtect ? 1u : 0u);
    mixStr(h, p.filmPrintPreset); mixD(h, p.filmPrintStrength); mixD(h, p.filmPrintLatitude);
    mixD(h, p.filmPrintDIR); mixD(h, p.filmPrintPreFlash); mixD(h, p.filmPrintWarmth);
    mixD(h, p.localHueShift);
    return stagePrefix + "|" + std::to_string(h);
}

bool RenderEngine::renderToGpu(ImageAsset& asset, const EditParams& p, const RenderOptions& opts,
                               gpu::GpuTexture& outResult, std::string& outError) {
    std::lock_guard<std::mutex> lk(gpu_.gpuMutex());
    const int maxDim = std::max(asset.decoded.width, asset.decoded.height);
    const bool useHist = (opts.forHistogram && maxDim > kMaxHistEdge);
    const bool useDraft = (!opts.forExport && !opts.fullRes && !useHist && opts.isInteractiveDraft && maxDim > kMaxDraftEdge);
    const bool useProxy = (!opts.forExport && !opts.fullRes && !useHist && !useDraft && maxDim > kMaxPreviewEdge);
    if (!uploadAssetIfNeeded(asset, useProxy, useDraft, useHist)) {
        outError = "Failed uploading image to GPU";
        return false;
    }

    const gpu::GpuTexture& baseTex = useHist ? asset.gpuHistProxy
                                   : (useDraft ? asset.gpuDraftProxy
                                   : (useProxy ? asset.gpuProxy : asset.gpuSource));
    const std::vector<float>* baseLinear = useHist ? &asset.histLinear
                                         : (useDraft ? &asset.draftLinear
                                         : (useProxy ? &asset.proxyLinear : &asset.decoded.rgbaLinear));

    gpu::GpuTexture geomTex;
    if (!buildGeometryInput(asset, p, opts, baseTex, baseLinear, geomTex, outError)) {
        return false;
    }

    if (opts.beforeOriginal) {
        outResult = std::move(geomTex);
        return true;
    }

    gpu::ScopedPooledTexture geomGuard;
    if (geomTex.pooled) {
        geomGuard = gpu::ScopedPooledTexture(gpu_, std::move(geomTex));
    }
    const gpu::GpuTexture& geomRef = geomGuard.tex.texture ? geomGuard.tex : geomTex;

    gpu::GpuTexture retouched = geomRef;
    retouched.pooled = false;
    if (!applyRetouch(asset, p, opts, retouched, outError)) return false;

    std::string stagePrefix = geometryCacheKey(geomRef, p, opts) + "|" + asset.retouchKey +
                              (useHist ? "|h" : (useDraft ? "|d" : (useProxy ? "|p" : "|f")));
    std::string globalKey = computeGlobalColorStageKey(p, stagePrefix);

    gpu::GpuTexture afterTex;
    const bool canCacheGlobal = !opts.forExport && !opts.forHistogram;
    if (canCacheGlobal && asset.globalStageKey == globalKey && asset.globalStageTex.texture &&
        asset.globalStageTex.width == retouched.width && asset.globalStageTex.height == retouched.height) {
        afterTex = asset.globalStageTex;
        afterTex.pooled = false;
    } else {
        if (!renderColorStages(retouched, p, false, afterTex, outError, opts.forHistogram ? nullptr : &asset, stagePrefix)) {
            return false;
        }
        if (canCacheGlobal) {
            afterTex.pooled = false;
            asset.globalStageKey = globalKey;
            asset.globalStageTex = afterTex;
        }
    }

    if (!applyLocalMasks(asset, geomRef, opts, p, afterTex, outError) ||
        !applyBokeh(asset, geomRef, opts, p, afterTex, outError)) {
        recycleIfPooled(afterTex);
        return false;
    }

    // Soft Proofing display pass (never baked into exports)
    if (!opts.forExport && opts.softProof.enabled) {
        if (auto* spSrv = softProofEngine_.getOrUploadTexture3D(gpu_, opts.softProof)) {
            gpu::GpuTexture proofed;
            if (!gpu_.borrowTexture2D(afterTex.width, afterTex.height, DXGI_FORMAT_R16G16B16A16_FLOAT, proofed) ||
                !pipeline_->dispatchLinearLut3D(afterTex, spSrv, proofed, SoftProofEngine::kCubeDim, 1.0f, true)) {
                if (proofed.texture) gpu_.recycleTexture2D(std::move(proofed));
                recycleIfPooled(afterTex);
                outError = "soft_proof_apply failed";
                return false;
            }
            recycleIfPooled(afterTex);
            afterTex = std::move(proofed);
        }
    }

    if (opts.clippingOverlay) {
        gpu::GpuTexture clipped;
        if (!gpu_.borrowTexture2D(afterTex.width, afterTex.height, DXGI_FORMAT_R16G16B16A16_FLOAT, clipped) ||
            !pipeline_->dispatchClippingOverlay(afterTex, clipped)) {
            if (clipped.texture) gpu_.recycleTexture2D(std::move(clipped));
            recycleIfPooled(afterTex);
            outError = "clipping_overlay failed";
            return false;
        }
        recycleIfPooled(afterTex);
        afterTex = std::move(clipped);
    }
    if (opts.splitComparison) {
        gpu::GpuTexture compTex;
        if (!gpu_.borrowTexture2D(geomRef.width, geomRef.height, DXGI_FORMAT_R16G16B16A16_FLOAT, compTex)) {
            recycleIfPooled(afterTex);
            outError = "Split comparison texture allocation failed";
            return false;
        }
        if (!pipeline_->dispatchSplitCompare(geomRef, afterTex, compTex, static_cast<float>(opts.splitPosition))) {
            gpu_.recycleTexture2D(std::move(compTex));
            recycleIfPooled(afterTex);
            outError = "split_compare dispatch failed";
            return false;
        }
        recycleIfPooled(afterTex);
        outResult = std::move(compTex);
        return true;
    }

    outResult = std::move(afterTex);
    return true;
}

bool RenderEngine::renderToGpu(ImageAsset& asset, const EditParams& params, bool forExport, bool clippingOverlay,
                               gpu::GpuTexture& outResult, std::string& outError) {
    RenderOptions opts{};
    opts.forExport = forExport;
    opts.fullRes = forExport;
    opts.clippingOverlay = clippingOverlay;
    return renderToGpu(asset, params, opts, outResult, outError);
}

bool RenderEngine::renderToReadback(ImageAsset& asset, const EditParams& params, bool forExport, bool clippingOverlay,
                                    int& outW, int& outH, std::vector<float>& outRGBA32F, std::string& outError, bool foregroundCutout) {
    RenderOptions options{};
    options.forExport = options.fullRes = forExport;
    options.clippingOverlay = clippingOverlay;
    options.foregroundCutout = forExport && foregroundCutout;
    gpu::GpuTexture resTex;
    if (!renderToGpu(asset, params, options, resTex, outError)) return false;
    outW = resTex.width;
    outH = resTex.height;
    std::lock_guard<std::mutex> lk(gpu_.gpuMutex());
    bool ok = gpu_.downloadTextureToRGBA32F(resTex, outRGBA32F);
    recycleIfPooled(resTex);
    if (!ok) {
        outError = "GPU texture readback failed";
        return false;
    }
    return true;
}

bool RenderEngine::renderThumbnailBgra8(ImageAsset& asset, const EditParams& params, int maxEdge,
                                        int& outW, int& outH, std::vector<uint8_t>& outBgra8, std::string& outError) {
    if (asset.decoded.width <= 0 || asset.decoded.height <= 0 || asset.decoded.rgbaLinear.empty()) {
        outError = "Empty image asset";
        return false;
    }
    int tw = 0, th = 0;
    std::vector<float> smallLin;
    downsampleLinearBilinear(asset.decoded.width, asset.decoded.height, asset.decoded.rgbaLinear.data(),
                             std::clamp(maxEdge, 32, 640), tw, th, smallLin);

    ImageAsset tmpAsset;
    tmpAsset.decoded.width = tw;
    tmpAsset.decoded.height = th;
    tmpAsset.decoded.rgbaLinear = std::move(smallLin);

    std::vector<float> edited;
    if (!renderToReadback(tmpAsset, params, true, false, outW, outH, edited, outError)) return false;

    auto toSrgb8 = [](float v) -> uint8_t {
        float a = std::clamp(v, 0.0f, 1.0f);
        float p = a <= 0.0031308f ? a * 12.92f : 1.055f * std::pow(a, 1.0f / 2.4f) - 0.055f;
        return static_cast<uint8_t>(std::clamp(std::lround(p * 255.0f), 0L, 255L));
    };

    const size_t pxCount = static_cast<size_t>(outW) * outH;
    outBgra8.resize(pxCount * 4ULL);
    for (size_t i = 0; i < pxCount; ++i) {
        outBgra8[i * 4 + 0] = toSrgb8(edited[i * 4 + 2]); // B
        outBgra8[i * 4 + 1] = toSrgb8(edited[i * 4 + 1]); // G
        outBgra8[i * 4 + 2] = toSrgb8(edited[i * 4 + 0]); // R
        outBgra8[i * 4 + 3] = 255;
    }
    return true;
}

static const std::array<uint8_t, 4097>& srgbLut4096() {
    static const std::array<uint8_t, 4097> lut = []() {
        std::array<uint8_t, 4097> table{};
        for (int i = 0; i <= 4096; ++i) {
            float a = static_cast<float>(i) / 4096.0f;
            float p = a <= 0.0031308f ? a * 12.92f : 1.055f * std::pow(a, 1.0f / 2.4f) - 0.055f;
            table[i] = static_cast<uint8_t>(std::clamp(std::lround(p * 255.0f), 0L, 255L));
        }
        return table;
    }();
    return lut;
}

bool RenderEngine::renderPreviewRgba8(ImageAsset& asset, const EditParams& params, const RenderOptions& opts,
                                      int& outW, int& outH, std::vector<uint8_t>& outRgba8, std::string& outError) {
    gpu::GpuTexture resTex;
    if (!renderToGpu(asset, params, opts, resTex, outError)) return false;
    outW = resTex.width;
    outH = resTex.height;
    std::vector<float> linear;
    {
        std::lock_guard<std::mutex> lk(gpu_.gpuMutex());
        bool ok = gpu_.downloadTextureToRGBA32F(resTex, linear);
        recycleIfPooled(resTex);
        if (!ok) {
            outError = "GPU preview readback failed";
            return false;
        }
    }
    const auto& lut = srgbLut4096();
    const ptrdiff_t pxCount = static_cast<ptrdiff_t>(outW) * static_cast<ptrdiff_t>(outH);
    outRgba8.resize(static_cast<size_t>(pxCount) * 4ULL);
    const float* src = linear.data();
    uint8_t* dst = outRgba8.data();
#pragma omp parallel for if(pxCount >= 65536) schedule(static)
    for (ptrdiff_t i = 0; i < pxCount; ++i) {
        const size_t o = static_cast<size_t>(i) * 4ULL;
        const float r = std::clamp(src[o + 0], 0.0f, 1.0f);
        const float g = std::clamp(src[o + 1], 0.0f, 1.0f);
        const float b = std::clamp(src[o + 2], 0.0f, 1.0f);
        dst[o + 0] = lut[static_cast<size_t>(r * 4096.0f + 0.5f)];
        dst[o + 1] = lut[static_cast<size_t>(g * 4096.0f + 0.5f)];
        dst[o + 2] = lut[static_cast<size_t>(b * 4096.0f + 0.5f)];
        dst[o + 3] = 255;
    }
    return true;
}

bool RenderEngine::sampleColor(ImageAsset& asset, const EditParams& params, double normX, double normY,
                               bool beforeAdjustments, std::array<double, 3>& outRgbLinear, std::string& outError) {
    RenderOptions opts{};
    opts.beforeOriginal = beforeAdjustments;
    gpu::GpuTexture tex;
    if (!renderToGpu(asset, params, opts, tex, outError)) return false;

    int w = tex.width, h = tex.height;
    int cx = std::clamp(static_cast<int>(std::lround(normX * (w - 1))), 0, w - 1);
    int cy = std::clamp(static_cast<int>(std::lround(normY * (h - 1))), 0, h - 1);
    int rad = std::clamp(std::min(w, h) / 250, 1, 5);
    int x0 = std::max(0, cx - rad);
    int y0 = std::max(0, cy - rad);
    int x1 = std::min(w - 1, cx + rad);
    int y1 = std::min(h - 1, cy + rad);
    int rw = x1 - x0 + 1;
    int rh = y1 - y0 + 1;

    std::vector<float> buf;
    {
        std::lock_guard<std::mutex> lk(gpu_.gpuMutex());
        bool ok = gpu_.downloadTextureRegionToRGBA32F(tex, x0, y0, rw, rh, buf);
        recycleIfPooled(tex);
        if (!ok) {
            outError = "Sampler GPU readback failed";
            return false;
        }
    }
    double sr = 0, sg = 0, sb = 0;
    int cnt = rw * rh;
    for (int i = 0; i < cnt; ++i) {
        size_t idx = static_cast<size_t>(i) * 4ULL;
        sr += buf[idx + 0];
        sg += buf[idx + 1];
        sb += buf[idx + 2];
    }
    if (cnt == 0) return false;
    outRgbLinear = {sr / cnt, sg / cnt, sb / cnt};
    return true;
}

AutoStraightenResult RenderEngine::autoStraightenResult(ImageAsset& asset) {
    return GeometryEngine::detectAutoStraighten(asset.decoded.width, asset.decoded.height,
                                                asset.decoded.rgbaLinear.data());
}

double RenderEngine::autoStraightenDegrees(ImageAsset& asset) {
    auto r = autoStraightenResult(asset);
    if (!r.valid || std::abs(r.angle) < 0.08) return 0.0;
    return r.angle;
}

std::string RenderEngine::autoToneJson(ImageAsset& asset, const std::string& forcedScene) {
    return AutoToneEngine::solveJson(asset.decoded.width, asset.decoded.height,
                                     asset.decoded.rgbaLinear.data(), forcedScene);
}

bool RenderEngine::computeHistogram(ImageAsset& asset, const EditParams& params,
                                    std::array<int32_t, 256>& r, std::array<int32_t, 256>& g,
                                    std::array<int32_t, 256>& b, std::array<int32_t, 256>& l) {
    r.fill(0); g.fill(0); b.fill(0); l.fill(0);
    RenderOptions opts{};
    opts.fullRes = false;
    opts.forHistogram = true;
    gpu::GpuTexture resTex;
    std::string err;
    if (!renderToGpu(asset, params, opts, resTex, err)) return false;

    std::vector<float> buf;
    int w = resTex.width, h = resTex.height;
    {
        std::lock_guard<std::mutex> lk(gpu_.gpuMutex());
        bool ok = gpu_.downloadTextureToRGBA32F(resTex, buf);
        recycleIfPooled(resTex);
        if (!ok) return false;
    }

    auto toPercBin = [](float v) -> int {
        float a = std::clamp(v, 0.0f, 1.0f);
        float p = a <= 0.0031308f ? a * 12.92f : 1.055f * std::pow(a, 1.0f / 2.4f) - 0.055f;
        return std::clamp(static_cast<int>(std::lround(p * 255.0f)), 0, 255);
    };

    const int step = std::max(1, std::max(w, h) / 256);
    for (int y = 0; y < h; y += step) {
        for (int x = 0; x < w; x += step) {
            size_t idx = (static_cast<size_t>(y) * w + x) * 4;
            int rb = toPercBin(buf[idx + 0]);
            int gb = toPercBin(buf[idx + 1]);
            int bb = toPercBin(buf[idx + 2]);
            int lb = std::clamp(static_cast<int>(std::lround(0.2126 * rb + 0.7152 * gb + 0.0722 * bb)), 0, 255);
            r[rb]++; g[gb]++; b[bb]++; l[lb]++;
        }
    }
    return true;
}

} // namespace phos::core
