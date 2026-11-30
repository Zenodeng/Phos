#include "core/soft_proof_engine.h"
#include <lcms2.h>
#include <nlohmann/json.hpp>
#include <windows.h>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <fstream>

namespace fs = std::filesystem;

namespace phos::core {

namespace {

inline double toPerc(double v) {
    double c = std::clamp(v, 0.0, 1.0);
    return c <= 0.0031308 ? c * 12.92 : 1.055 * std::pow(c, 1.0 / 2.4) - 0.055;
}

inline double toLin(double v) {
    double c = std::clamp(v, 0.0, 1.0);
    return c <= 0.04045 ? c / 12.92 : std::pow((c + 0.055) / 1.055, 2.4);
}

std::string pathToUtf8(const fs::path& p) {
    auto u8 = p.u8string();
    return std::string(reinterpret_cast<const char*>(u8.data()), u8.size());
}

fs::path utf8ToPath(const std::string& s) {
    return fs::path(reinterpret_cast<const char8_t*>(s.c_str()));
}

struct ScopedCmsProfile {
    cmsHPROFILE h = nullptr;
    ScopedCmsProfile() = default;
    explicit ScopedCmsProfile(cmsHPROFILE p) : h(p) {}
    ~ScopedCmsProfile() { if (h) cmsCloseProfile(h); }
    ScopedCmsProfile(const ScopedCmsProfile&) = delete;
    ScopedCmsProfile& operator=(const ScopedCmsProfile&) = delete;
    ScopedCmsProfile(ScopedCmsProfile&& o) noexcept : h(o.h) { o.h = nullptr; }
    ScopedCmsProfile& operator=(ScopedCmsProfile&& o) noexcept {
        if (this != &o) { if (h) cmsCloseProfile(h); h = o.h; o.h = nullptr; }
        return *this;
    }
    explicit operator bool() const { return h != nullptr; }
};

cmsToneCurve* makeSrgbTransferCurve() {
    // IEC 61966-2-1 parametric type 4: Y = (a*X + b)^g for X >= d, c*X for X < d
    cmsFloat64Number params[5] = {2.4, 1.0 / 1.055, 0.055 / 1.055, 1.0 / 12.92, 0.04045};
    return cmsBuildParametricToneCurve(nullptr, 4, params);
}

ScopedCmsProfile createDisplayP3Profile() {
    cmsCIExyY white{0.3127, 0.3290, 1.0};
    cmsCIExyYTRIPLE primaries{
        {0.680, 0.320, 1.0},
        {0.265, 0.690, 1.0},
        {0.150, 0.060, 1.0}
    };
    cmsToneCurve* tc = makeSrgbTransferCurve();
    cmsToneCurve* curves[3] = {tc, tc, tc};
    cmsHPROFILE p = cmsCreateRGBProfile(&white, &primaries, curves);
    cmsFreeToneCurve(tc);
    return ScopedCmsProfile(p);
}

ScopedCmsProfile createAdobeRgbProfile() {
    cmsCIExyY white{0.3127, 0.3290, 1.0};
    cmsCIExyYTRIPLE primaries{
        {0.6400, 0.3300, 1.0},
        {0.2100, 0.7100, 1.0},
        {0.1500, 0.0600, 1.0}
    };
    cmsToneCurve* tc = cmsBuildGamma(nullptr, 563.0 / 256.0);
    cmsToneCurve* curves[3] = {tc, tc, tc};
    cmsHPROFILE p = cmsCreateRGBProfile(&white, &primaries, curves);
    cmsFreeToneCurve(tc);
    return ScopedCmsProfile(p);
}

ScopedCmsProfile openProfileFromPath(const fs::path& p, std::vector<uint8_t>* outBytes = nullptr) {
    std::ifstream ifs(p, std::ios::binary | std::ios::ate);
    if (!ifs) return {};
    auto sz = ifs.tellg();
    if (sz <= 0 || sz > 16LL * 1024 * 1024) return {};
    std::vector<uint8_t> bytes(static_cast<size_t>(sz));
    ifs.seekg(0);
    if (!ifs.read(reinterpret_cast<char*>(bytes.data()), sz)) return {};
    cmsHPROFILE h = cmsOpenProfileFromMem(bytes.data(), static_cast<cmsUInt32Number>(bytes.size()));
    if (!h) return {};
    if (outBytes) *outBytes = std::move(bytes);
    return ScopedCmsProfile(h);
}

ScopedCmsProfile createGenericCmykProfile(bool& outIsCmyk) {
    // Prefer standard Windows system SWOP CMYK profile when installed
    wchar_t sysDir[MAX_PATH]{};
    if (GetSystemDirectoryW(sysDir, MAX_PATH) > 0) {
        fs::path swop = fs::path(sysDir) / L"spool" / L"drivers" / L"color" / L"RSWOP.icm";
        if (auto p = openProfileFromPath(swop)) {
            outIsCmyk = (cmsGetColorSpace(p.h) == cmsSigCmykData);
            return p;
        }
    }
    // Fallback narrow print-like gamut RGB profile when running on minimal images without RSWOP.icm
    cmsCIExyY white{0.3457, 0.3585, 1.0}; // D50 print paper
    cmsCIExyYTRIPLE primaries{
        {0.610, 0.340, 1.0},
        {0.300, 0.590, 1.0},
        {0.170, 0.110, 1.0}
    };
    cmsToneCurve* tc = cmsBuildGamma(nullptr, 2.2);
    cmsToneCurve* curves[3] = {tc, tc, tc};
    cmsHPROFILE p = cmsCreateRGBProfile(&white, &primaries, curves);
    cmsFreeToneCurve(tc);
    outIsCmyk = true;
    return ScopedCmsProfile(p);
}

ScopedCmsProfile resolveProfileById(const std::string& id, const fs::path& iccDir, bool& outIsCmyk) {
    outIsCmyk = false;
    if (id.empty() || id == "sRGB") return ScopedCmsProfile(cmsCreate_sRGBProfile());
    if (id == "displayP3") return createDisplayP3Profile();
    if (id == "adobeRGB") return createAdobeRgbProfile();
    if (id == "genericCMYK") return createGenericCmykProfile(outIsCmyk);

    if (!iccDir.empty()) {
        if (auto p = openProfileFromPath(iccDir / utf8ToPath(id))) {
            outIsCmyk = (cmsGetColorSpace(p.h) == cmsSigCmykData);
            return p;
        }
    }
    if (auto p = openProfileFromPath(utf8ToPath(id))) {
        outIsCmyk = (cmsGetColorSpace(p.h) == cmsSigCmykData);
        return p;
    }
    return ScopedCmsProfile(cmsCreate_sRGBProfile());
}

} // namespace

SoftProofConfig SoftProofConfig::fromJson(const std::string& jsonUtf8) {
    SoftProofConfig cfg;
    if (jsonUtf8.empty()) return cfg;
    auto j = nlohmann::json::parse(jsonUtf8, nullptr, false);
    if (!j.is_object()) return cfg;
    cfg.enabled = j.value("enabled", false);
    cfg.profileId = j.value("profileID", j.value("profileId", std::string("sRGB")));
    cfg.intent = j.value("intent", std::string("perceptual"));
    cfg.simulatePaperAndInk = j.value("simulatePaperAndInk", false);
    cfg.gamutWarning = j.value("gamutWarning", false);
    return cfg;
}

void SoftProofEngine::setIccDirectory(const fs::path& dir) {
    std::lock_guard<std::mutex> lk(mutex_);
    iccDir_ = dir;
    gpuCubeLru_.clear();
}

void SoftProofEngine::clearCache() {
    std::lock_guard<std::mutex> lk(mutex_);
    gpuCubeLru_.clear();
}

std::string SoftProofEngine::listProfilesJson() {
    nlohmann::json arr = nlohmann::json::array();
    arr.push_back({{"id", "sRGB"}, {"name", "sRGB（网页/社媒）"}, {"isCMYK", false}, {"isCustom", false}});
    arr.push_back({{"id", "displayP3"}, {"name", "Display P3（Apple 广色域）"}, {"isCMYK", false}, {"isCustom", false}});
    arr.push_back({{"id", "adobeRGB"}, {"name", "Adobe RGB (1998)"}, {"isCMYK", false}, {"isCustom", false}});
    arr.push_back({{"id", "genericCMYK"}, {"name", "Generic CMYK（四色胶印）"}, {"isCMYK", true}, {"isCustom", false}});

    std::error_code ec;
    if (!iccDir_.empty() && fs::exists(iccDir_, ec)) {
        std::vector<fs::path> files;
        for (const auto& e : fs::directory_iterator(iccDir_, ec)) {
            if (!e.is_regular_file(ec)) continue;
            auto ext = e.path().extension().string();
            for (auto& ch : ext) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
            if (ext == ".icc" || ext == ".icm") files.push_back(e.path());
        }
        std::sort(files.begin(), files.end());
        for (const auto& f : files) {
            if (auto prof = openProfileFromPath(f)) {
                auto cs = cmsGetColorSpace(prof.h);
                if (cs == cmsSigRgbData || cs == cmsSigCmykData || cs == cmsSigGrayData) {
                    arr.push_back({
                        {"id", pathToUtf8(f.filename())},
                        {"name", pathToUtf8(f.stem())},
                        {"isCMYK", cs == cmsSigCmykData},
                        {"isCustom", true}
                    });
                }
            }
        }
    }
    return arr.dump();
}

bool SoftProofEngine::importIccFile(const fs::path& sourcePath, std::string& outProfileId, std::string& outError) {
    std::vector<uint8_t> bytes;
    auto prof = openProfileFromPath(sourcePath, &bytes);
    if (!prof) {
        outError = "Invalid or unreadable ICC/ICM profile";
        return false;
    }
    auto cs = cmsGetColorSpace(prof.h);
    if (cs != cmsSigRgbData && cs != cmsSigCmykData && cs != cmsSigGrayData) {
        outError = "Unsupported ICC color space (requires RGB, CMYK, or Gray)";
        return false;
    }

    std::error_code ec;
    fs::create_directories(iccDir_, ec);
    const fs::path dest = iccDir_ / sourcePath.filename();
    std::ofstream ofs(dest, std::ios::binary | std::ios::trunc);
    if (!ofs || !ofs.write(reinterpret_cast<const char*>(bytes.data()), static_cast<std::streamsize>(bytes.size()))) {
        outError = "Failed writing ICC profile to ICCProfiles directory";
        return false;
    }
    ofs.close();

    outProfileId = pathToUtf8(dest.filename());
    clearCache();
    return true;
}

bool SoftProofEngine::buildProofCubeRgba32f(const SoftProofConfig& config, std::vector<float>& outRgba32f) {
    constexpr int D = kCubeDim;
    const size_t total = static_cast<size_t>(D) * D * D;
    const double last = static_cast<double>(D - 1);

    ScopedCmsProfile p3Src = createDisplayP3Profile();
    ScopedCmsProfile srgbDst(cmsCreate_sRGBProfile());
    bool isCmyk = false;
    ScopedCmsProfile target = resolveProfileById(config.profileId, iccDir_, isCmyk);
    if (!p3Src || !srgbDst || !target) return false;

    const cmsColorSpaceSignature targetSig = cmsGetColorSpace(target.h);
    cmsUInt32Number targetFmt = TYPE_RGB_FLT;
    size_t targetFloatsPerPx = 3;
    if (targetSig == cmsSigCmykData) {
        targetFmt = TYPE_CMYK_FLT;
        targetFloatsPerPx = 4;
    } else if (targetSig == cmsSigGrayData) {
        targetFmt = TYPE_GRAY_FLT;
        targetFloatsPerPx = 1;
    }

    const cmsUInt32Number intent = (config.intent == "relativeColorimetric")
        ? INTENT_RELATIVE_COLORIMETRIC
        : INTENT_PERCEPTUAL;

    cmsHTRANSFORM toTarget = cmsCreateTransform(
        p3Src.h, TYPE_RGB_FLT,
        target.h, targetFmt,
        intent, cmsFLAGS_BLACKPOINTCOMPENSATION);
    cmsHTRANSFORM backToSrgb = cmsCreateTransform(
        target.h, targetFmt,
        srgbDst.h, TYPE_RGB_FLT,
        INTENT_RELATIVE_COLORIMETRIC, cmsFLAGS_BLACKPOINTCOMPENSATION);
    if (!toTarget || !backToSrgb) {
        if (toTarget) cmsDeleteTransform(toTarget);
        if (backToSrgb) cmsDeleteTransform(backToSrgb);
        return false;
    }

    // Build 33^3 perceptual Display P3 input lattice matching upstream SoftProofEngine.swift
    std::vector<float> p3In(total * 3);
    std::vector<double> origSrgb(total * 3);
    for (int bi = 0; bi < D; ++bi) {
        for (int gi = 0; gi < D; ++gi) {
            for (int ri = 0; ri < D; ++ri) {
                double rl = ri / last, gl = gi / last, bl = bi / last;
                size_t idx = static_cast<size_t>(bi) * D * D + static_cast<size_t>(gi) * D + ri;
                origSrgb[idx * 3 + 0] = toPerc(rl);
                origSrgb[idx * 3 + 1] = toPerc(gl);
                origSrgb[idx * 3 + 2] = toPerc(bl);

                double p3r = std::clamp(0.8224621 * rl + 0.1775380 * gl, 0.0, 1.0);
                double p3g = std::clamp(0.0331941 * rl + 0.9668058 * gl, 0.0, 1.0);
                double p3b = std::clamp(0.0170827 * rl + 0.0723974 * gl + 0.9105199 * bl, 0.0, 1.0);
                p3In[idx * 3 + 0] = static_cast<float>(toPerc(p3r));
                p3In[idx * 3 + 1] = static_cast<float>(toPerc(p3g));
                p3In[idx * 3 + 2] = static_cast<float>(toPerc(p3b));
            }
        }
    }

    std::vector<float> targetBuf(total * targetFloatsPerPx);
    std::vector<float> rtSrgb(total * 3);
    cmsDoTransform(toTarget, p3In.data(), targetBuf.data(), static_cast<cmsUInt32Number>(total));
    cmsDoTransform(backToSrgb, targetBuf.data(), rtSrgb.data(), static_cast<cmsUInt32Number>(total));
    cmsDeleteTransform(toTarget);
    cmsDeleteTransform(backToSrgb);

    const double gamutThreshold = isCmyk ? 0.048 : 0.036;
    outRgba32f.assign(total * 4, 0.0f);
    for (size_t idx = 0; idx < total; ++idx) {
        double pr = std::clamp<double>(rtSrgb[idx * 3 + 0], 0.0, 1.0);
        double pg = std::clamp<double>(rtSrgb[idx * 3 + 1], 0.0, 1.0);
        double pb = std::clamp<double>(rtSrgb[idx * 3 + 2], 0.0, 1.0);

        double oR = origSrgb[idx * 3 + 0];
        double oG = origSrgb[idx * 3 + 1];
        double oB = origSrgb[idx * 3 + 2];
        double delta = std::sqrt((pr - oR) * (pr - oR) + (pg - oG) * (pg - oG) + (pb - oB) * (pb - oB));

        if (config.simulatePaperAndInk) {
            double dMaxLift = isCmyk ? 0.045 : 0.022;
            double whiteR = isCmyk ? 0.945 : 0.972;
            double whiteG = isCmyk ? 0.938 : 0.968;
            double whiteB = isCmyk ? 0.915 : 0.954;
            pr = dMaxLift + pr * (whiteR - dMaxLift);
            pg = dMaxLift + pg * (whiteG - dMaxLift);
            pb = dMaxLift + pb * (whiteB - dMaxLift);
        }

        if (config.gamutWarning && delta > gamutThreshold) {
            double strength = std::clamp((delta - gamutThreshold) / 0.06, 0.35, 0.92);
            pr = pr * (1.0 - strength) + 0.04 * strength;
            pg = pg * (1.0 - strength) + 0.86 * strength;
            pb = pb * (1.0 - strength) + 0.96 * strength;
        }

        outRgba32f[idx * 4 + 0] = static_cast<float>(toLin(pr));
        outRgba32f[idx * 4 + 1] = static_cast<float>(toLin(pg));
        outRgba32f[idx * 4 + 2] = static_cast<float>(toLin(pb));
        outRgba32f[idx * 4 + 3] = 1.0f;
    }
    return true;
}

ID3D11ShaderResourceView* SoftProofEngine::getOrUploadTexture3D(gpu::D3D11Context& gpu, const SoftProofConfig& config) {
    if (!config.enabled) return nullptr;
    const std::string key = config.profileId + "|" + config.intent + "|"
        + (config.simulatePaperAndInk ? "1" : "0") + "|" + (config.gamutWarning ? "1" : "0");

    {
        std::lock_guard<std::mutex> lk(mutex_);
        for (auto it = gpuCubeLru_.begin(); it != gpuCubeLru_.end(); ++it) {
            if (it->first == key) {
                gpuCubeLru_.splice(gpuCubeLru_.begin(), gpuCubeLru_, it);
                return it->second.srv.Get();
            }
        }
    }

    std::vector<float> cube;
    if (!buildProofCubeRgba32f(config, cube)) return nullptr;

    D3D11_TEXTURE3D_DESC td{};
    td.Width = kCubeDim;
    td.Height = kCubeDim;
    td.Depth = kCubeDim;
    td.MipLevels = 1;
    td.Format = DXGI_FORMAT_R32G32B32A32_FLOAT;
    td.Usage = D3D11_USAGE_IMMUTABLE;
    td.BindFlags = D3D11_BIND_SHADER_RESOURCE;

    D3D11_SUBRESOURCE_DATA init{};
    init.pSysMem = cube.data();
    init.SysMemPitch = kCubeDim * 4 * sizeof(float);
    init.SysMemSlicePitch = kCubeDim * kCubeDim * 4 * sizeof(float);

    GpuCubeEntry entry;
    if (FAILED(gpu.device()->CreateTexture3D(&td, &init, &entry.texture))) return nullptr;
    if (FAILED(gpu.device()->CreateShaderResourceView(entry.texture.Get(), nullptr, &entry.srv))) return nullptr;

    ID3D11ShaderResourceView* ret = entry.srv.Get();
    std::lock_guard<std::mutex> lk(mutex_);
    gpuCubeLru_.emplace_front(key, std::move(entry));
    while (gpuCubeLru_.size() > kMaxGpuCubes) gpuCubeLru_.pop_back();
    return ret;
}

bool SoftProofEngine::convertLinearRgbaToCustomIcc(const float* rgbaLinear, int width, int height,
                                                   const fs::path& iccPath,
                                                   int bitDepth, bool keepAlpha,
                                                   std::vector<uint8_t>& outIccBytes,
                                                   std::vector<uint8_t>& outEncodedPixels,
                                                   int& outChannels,
                                                   std::string& outError) {
    if (!rgbaLinear || width <= 0 || height <= 0) {
        outError = "Invalid image buffer for ICC conversion";
        return false;
    }
    auto dstProf = openProfileFromPath(iccPath, &outIccBytes);
    if (!dstProf) {
        outError = "Cannot open custom ICC profile";
        return false;
    }
    const auto dstSig = cmsGetColorSpace(dstProf.h);
    if (dstSig != cmsSigRgbData && dstSig != cmsSigGrayData && dstSig != cmsSigCmykData) {
        outError = "Unsupported custom ICC color space";
        return false;
    }

    // Source is linear sRGB (gamma 1.0)
    cmsCIExyY d65{0.3127, 0.3290, 1.0};
    cmsCIExyYTRIPLE srgbPrim{
        {0.6400, 0.3300, 1.0},
        {0.3000, 0.6000, 1.0},
        {0.1500, 0.0600, 1.0}
    };
    cmsToneCurve* linCurve = cmsBuildGamma(nullptr, 1.0);
    cmsToneCurve* curves[3] = {linCurve, linCurve, linCurve};
    ScopedCmsProfile srcProf(cmsCreateRGBProfile(&d65, &srgbPrim, curves));
    cmsFreeToneCurve(linCurve);
    if (!srcProf) {
        outError = "Failed creating linear sRGB source profile";
        return false;
    }

    const size_t pxCount = static_cast<size_t>(width) * height;
    std::vector<float> srcRgb(pxCount * 3);
    for (size_t i = 0; i < pxCount; ++i) {
        srcRgb[i * 3 + 0] = std::clamp(rgbaLinear[i * 4 + 0], 0.0f, 1.0f);
        srcRgb[i * 3 + 1] = std::clamp(rgbaLinear[i * 4 + 1], 0.0f, 1.0f);
        srcRgb[i * 3 + 2] = std::clamp(rgbaLinear[i * 4 + 2], 0.0f, 1.0f);
    }

    // If destination is CMYK, convert via CMYK and round-trip into sRGB display-ready BGR for JPEG/PNG containers
    // while keeping the proofed appearance; for RGB/Gray ICCs, encode directly into target profile values + embed ICC bytes.
    if (dstSig == cmsSigCmykData) {
        ScopedCmsProfile srgbOut(cmsCreate_sRGBProfile());
        cmsHTRANSFORM t1 = cmsCreateTransform(srcProf.h, TYPE_RGB_FLT, dstProf.h, TYPE_CMYK_FLT,
                                              INTENT_PERCEPTUAL, cmsFLAGS_BLACKPOINTCOMPENSATION);
        cmsHTRANSFORM t2 = cmsCreateTransform(dstProf.h, TYPE_CMYK_FLT, srgbOut.h, TYPE_RGB_FLT,
                                              INTENT_RELATIVE_COLORIMETRIC, cmsFLAGS_BLACKPOINTCOMPENSATION);
        if (!t1 || !t2) {
            if (t1) cmsDeleteTransform(t1);
            if (t2) cmsDeleteTransform(t2);
            outError = "Failed creating CMYK ICC transform";
            return false;
        }
        std::vector<float> cmyk(pxCount * 4), rgbOut(pxCount * 3);
        cmsDoTransform(t1, srcRgb.data(), cmyk.data(), static_cast<cmsUInt32Number>(pxCount));
        cmsDoTransform(t2, cmyk.data(), rgbOut.data(), static_cast<cmsUInt32Number>(pxCount));
        cmsDeleteTransform(t1);
        cmsDeleteTransform(t2);
        // Embed sRGB profile since output pixels are sRGB-proofed RGB (prevents RGB container rejecting CMYK ICC)
        cmsUInt32Number srgbLen = 0;
        if (cmsSaveProfileToMem(srgbOut.h, nullptr, &srgbLen) && srgbLen > 0) {
            outIccBytes.resize(srgbLen);
            cmsSaveProfileToMem(srgbOut.h, outIccBytes.data(), &srgbLen);
        }
        outChannels = keepAlpha ? 4 : 3;
        if (bitDepth == 16) {
            outEncodedPixels.resize(pxCount * outChannels * 2);
            auto* dst = reinterpret_cast<uint16_t*>(outEncodedPixels.data());
            for (size_t i = 0; i < pxCount; ++i) {
                dst[i * outChannels + 0] = static_cast<uint16_t>(std::lround(std::clamp(rgbOut[i * 3 + 2], 0.0f, 1.0f) * 65535.0f));
                dst[i * outChannels + 1] = static_cast<uint16_t>(std::lround(std::clamp(rgbOut[i * 3 + 1], 0.0f, 1.0f) * 65535.0f));
                dst[i * outChannels + 2] = static_cast<uint16_t>(std::lround(std::clamp(rgbOut[i * 3 + 0], 0.0f, 1.0f) * 65535.0f));
                if (keepAlpha) dst[i * outChannels + 3] = static_cast<uint16_t>(std::lround(std::clamp(rgbaLinear[i * 4 + 3], 0.0f, 1.0f) * 65535.0f));
            }
        } else {
            outEncodedPixels.resize(pxCount * outChannels);
            for (size_t i = 0; i < pxCount; ++i) {
                outEncodedPixels[i * outChannels + 0] = static_cast<uint8_t>(std::lround(std::clamp(rgbOut[i * 3 + 2], 0.0f, 1.0f) * 255.0f));
                outEncodedPixels[i * outChannels + 1] = static_cast<uint8_t>(std::lround(std::clamp(rgbOut[i * 3 + 1], 0.0f, 1.0f) * 255.0f));
                outEncodedPixels[i * outChannels + 2] = static_cast<uint8_t>(std::lround(std::clamp(rgbOut[i * 3 + 0], 0.0f, 1.0f) * 255.0f));
                if (keepAlpha) outEncodedPixels[i * outChannels + 3] = static_cast<uint8_t>(std::lround(std::clamp(rgbaLinear[i * 4 + 3], 0.0f, 1.0f) * 255.0f));
            }
        }
        return true;
    }

    const bool isGray = (dstSig == cmsSigGrayData);
    cmsHTRANSFORM xform = cmsCreateTransform(
        srcProf.h, TYPE_RGB_FLT,
        dstProf.h, isGray ? TYPE_GRAY_FLT : TYPE_RGB_FLT,
        INTENT_PERCEPTUAL, cmsFLAGS_BLACKPOINTCOMPENSATION);
    if (!xform) {
        outError = "Failed creating custom ICC transform";
        return false;
    }

    std::vector<float> converted(pxCount * (isGray ? 1 : 3));
    cmsDoTransform(xform, srcRgb.data(), converted.data(), static_cast<cmsUInt32Number>(pxCount));
    cmsDeleteTransform(xform);

    outChannels = isGray ? 1 : (keepAlpha ? 4 : 3);
    if (bitDepth == 16) {
        outEncodedPixels.resize(pxCount * outChannels * 2);
        auto* dst = reinterpret_cast<uint16_t*>(outEncodedPixels.data());
        for (size_t i = 0; i < pxCount; ++i) {
            if (isGray) {
                dst[i] = static_cast<uint16_t>(std::lround(std::clamp(converted[i], 0.0f, 1.0f) * 65535.0f));
            } else {
                dst[i * outChannels + 0] = static_cast<uint16_t>(std::lround(std::clamp(converted[i * 3 + 2], 0.0f, 1.0f) * 65535.0f));
                dst[i * outChannels + 1] = static_cast<uint16_t>(std::lround(std::clamp(converted[i * 3 + 1], 0.0f, 1.0f) * 65535.0f));
                dst[i * outChannels + 2] = static_cast<uint16_t>(std::lround(std::clamp(converted[i * 3 + 0], 0.0f, 1.0f) * 65535.0f));
                if (keepAlpha) dst[i * outChannels + 3] = static_cast<uint16_t>(std::lround(std::clamp(rgbaLinear[i * 4 + 3], 0.0f, 1.0f) * 65535.0f));
            }
        }
    } else {
        outEncodedPixels.resize(pxCount * outChannels);
        for (size_t i = 0; i < pxCount; ++i) {
            if (isGray) {
                outEncodedPixels[i] = static_cast<uint8_t>(std::lround(std::clamp(converted[i], 0.0f, 1.0f) * 255.0f));
            } else {
                outEncodedPixels[i * outChannels + 0] = static_cast<uint8_t>(std::lround(std::clamp(converted[i * 3 + 2], 0.0f, 1.0f) * 255.0f));
                outEncodedPixels[i * outChannels + 1] = static_cast<uint8_t>(std::lround(std::clamp(converted[i * 3 + 1], 0.0f, 1.0f) * 255.0f));
                outEncodedPixels[i * outChannels + 2] = static_cast<uint8_t>(std::lround(std::clamp(converted[i * 3 + 0], 0.0f, 1.0f) * 255.0f));
                if (keepAlpha) outEncodedPixels[i * outChannels + 3] = static_cast<uint8_t>(std::lround(std::clamp(rgbaLinear[i * 4 + 3], 0.0f, 1.0f) * 255.0f));
            }
        }
    }
    return true;
}

} // namespace phos::core
