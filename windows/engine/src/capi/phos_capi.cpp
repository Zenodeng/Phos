#include "phos_capi.h"
#include "ai/super_resolution.h"
#include "ai/color_match.h"
#include "ai/smart_culling.h"
#include "core/edit_params.h"
#include "core/guided_upright.h"
#include "core/panorama_engine.h"
#include "core/render_engine.h"
#include "core/frame_fusion.h"
#include "gpu/swapchain_presenter.h"
#include "io/raw_decoder.h"
#include "io/image_export.h"
#include <nlohmann/json.hpp>
#include <algorithm>
#include <cstdio>
#include <cstring>
#include <filesystem>
#include <memory>
#include <sstream>

using namespace phos::core;
using namespace phos::gpu;
using namespace phos::io;

static void writeOutStr(char* dst, int32_t cap, const std::string& s) {
    if (!dst || cap <= 0) return;
    size_t n = std::min(static_cast<size_t>(cap - 1), s.size());
    std::memcpy(dst, s.data(), n);
    dst[n] = '\0';
}

static void fillImageInfo(const DecodedImage& d, PhosImageInfo* out) {
    if (!out) return;
    std::memset(out, 0, sizeof(*out));
    out->width = d.width;
    out->height = d.height;
    out->isRaw = d.isRaw ? 1 : 0;
    out->hasDisparity = d.hasDisparity ? 1 : 0;
    out->iso = d.iso;
    out->shutterSeconds = d.shutterSeconds;
    out->aperture = d.aperture;
    out->focalLengthMm = d.focalLengthMm;
    writeOutStr(out->cameraMake, sizeof(out->cameraMake), d.cameraMake);
    writeOutStr(out->cameraModel, sizeof(out->cameraModel), d.cameraModel);
    writeOutStr(out->lensModel, sizeof(out->lensModel), d.lensModel);
}

static std::filesystem::path utf8ToPath(const char* s) {
    return std::filesystem::path(reinterpret_cast<const char8_t*>(s));
}

#define PHOS_CAPI_TRY_BEGIN try {
#define PHOS_CAPI_TRY_END_ERR(outErr, outCap) \
    } catch (const std::exception& ex) { \
        writeOutStr((outErr), (outCap), ex.what()); \
        return 98; \
    } catch (...) { \
        writeOutStr((outErr), (outCap), "Unexpected native exception"); \
        return 99; \
    }
#define PHOS_CAPI_TRY_END_RET(failCode) \
    } catch (...) { \
        return (failCode); \
    }

extern "C" {

PHOS_API PhosEngineHandle phos_engine_create(const char* shaderDirUtf8, const char* assetsDirUtf8) {
    try {
        auto* eng = new RenderEngine();
        std::filesystem::path sdir = shaderDirUtf8 ? utf8ToPath(shaderDirUtf8) : std::filesystem::path("shaders");
        std::filesystem::path adir = assetsDirUtf8 ? utf8ToPath(assetsDirUtf8) : std::filesystem::path("assets");
        std::string err;
        if (!eng->initialize(sdir, adir, err)) {
            std::fprintf(stderr, "[PhosEngine] initialize failed: %s\n", err.c_str());
            delete eng;
            return nullptr;
        }
        return eng;
    } catch (...) {
        return nullptr;
    }
}

PHOS_API void phos_engine_destroy(PhosEngineHandle engine) {
    if (!engine) return;
    auto* eng = static_cast<RenderEngine*>(engine);
    eng->shutdown();
    delete eng;
}

PHOS_API int32_t phos_engine_self_test(PhosEngineHandle engine, char* outReportUtf8, int32_t outReportCap) {
    if (!engine) {
        writeOutStr(outReportUtf8, outReportCap, "Engine handle is null");
        return 1;
    }
    auto* eng = static_cast<RenderEngine*>(engine);
    std::string missing;
    bool ok = eng->gpu().isAvailable() && eng->pipeline().selfTestAllKernels(missing);
    std::ostringstream oss;
    oss << "GPU=" << eng->gpu().adapterName()
        << "; Kernels=" << D3D11Pipeline::allKernelNames().size()
        << "; LensProfiles=" << eng->lensStore().profileCount()
        << "; Status=" << (ok ? "OK" : ("Missing: " + missing));
    writeOutStr(outReportUtf8, outReportCap, oss.str());
    return ok ? 0 : 2;
}

PHOS_API int32_t phos_gpu_verify_all_kernels(PhosEngineHandle engine, char* outErrorUtf8, int32_t outErrorCap) {
    if (!engine) {
        writeOutStr(outErrorUtf8, outErrorCap, "Null engine");
        return 1;
    }
    auto* eng = static_cast<RenderEngine*>(engine);
    std::string missing;
    if (!eng->pipeline().selfTestAllKernels(missing)) {
        writeOutStr(outErrorUtf8, outErrorCap, "Missing kernels: " + missing);
        return 2;
    }
    return 0;
}

PHOS_API int32_t phos_image_open_ex(
    PhosEngineHandle engine,
    const char* filePathUtf8,
    int32_t rawEmbeddedLensCorrection,
    int32_t libRawHighlightMode,
    PhosImageHandle* outImage,
    PhosImageInfo* outInfo,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (!engine || !filePathUtf8 || !outImage) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid arguments");
        return 1;
    }
    PHOS_CAPI_TRY_BEGIN
    auto asset = std::make_unique<ImageAsset>();
    std::string err;
    if (!decodeImageFile(filePathUtf8, rawEmbeddedLensCorrection != 0, libRawHighlightMode, asset->decoded, err)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 2;
    }
    fillImageInfo(asset->decoded, outInfo);
    *outImage = asset.release();
    return 0;
    PHOS_CAPI_TRY_END_ERR(outErrorUtf8, outErrorCap)
}

PHOS_API int32_t phos_image_open(
    PhosEngineHandle engine,
    const char* filePathUtf8,
    int32_t rawEmbeddedLensCorrection,
    PhosImageHandle* outImage,
    PhosImageInfo* outInfo,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    return phos_image_open_ex(engine, filePathUtf8, rawEmbeddedLensCorrection, 5, outImage, outInfo, outErrorUtf8, outErrorCap);
}

PHOS_API int32_t phos_image_create_rgba32f(
    PhosEngineHandle engine,
    int32_t width,
    int32_t height,
    const float* rgbaFloatPixels,
    PhosImageHandle* outImage)
{
    if (!engine || !rgbaFloatPixels || !outImage || width <= 0 || height <= 0) return 1;
    auto asset = std::make_unique<ImageAsset>();
    asset->decoded.width = width;
    asset->decoded.height = height;
    const size_t n = static_cast<size_t>(width) * static_cast<size_t>(height) * 4;
    asset->decoded.rgbaLinear.assign(rgbaFloatPixels, rgbaFloatPixels + n);
    *outImage = asset.release();
    return 0;
}

PHOS_API void phos_image_get_info(PhosImageHandle image, PhosImageInfo* outInfo) {
    if (!image || !outInfo) return;
    fillImageInfo(static_cast<ImageAsset*>(image)->decoded, outInfo);
}

PHOS_API void phos_image_release(PhosImageHandle image) {
    delete static_cast<ImageAsset*>(image);
}

PHOS_API int32_t phos_render_readback_rgba32f(
    PhosEngineHandle engine,
    PhosImageHandle image,
    const char* paramsJsonUtf8,
    int32_t forExport,
    int32_t clippingOverlay,
    int32_t* outWidth,
    int32_t* outHeight,
    float* outBuffer,
    int32_t maxFloatCount,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (!engine || !image) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid handle");
        return 1;
    }
    PHOS_CAPI_TRY_BEGIN
    auto* eng = static_cast<RenderEngine*>(engine);
    auto* asset = static_cast<ImageAsset*>(image);
    EditParams params = EditParams::fromJson(paramsJsonUtf8 ? paramsJsonUtf8 : "");
    int w = 0, h = 0;
    std::vector<float> buf;
    std::string err;
    if (!eng->renderToReadback(*asset, params, forExport != 0, clippingOverlay != 0, w, h, buf, err)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 2;
    }
    if (outWidth) *outWidth = w;
    if (outHeight) *outHeight = h;
    if (outBuffer) {
        const uint64_t needed = static_cast<uint64_t>(std::max(0, w)) * static_cast<uint64_t>(std::max(0, h)) * 4ULL;
        if (maxFloatCount < 0 || static_cast<uint64_t>(maxFloatCount) < needed || buf.size() < needed) {
            writeOutStr(outErrorUtf8, outErrorCap, "Output buffer too small");
            return 3;
        }
        std::memcpy(outBuffer, buf.data(), static_cast<size_t>(needed) * sizeof(float));
    }
    return 0;
    PHOS_CAPI_TRY_END_ERR(outErrorUtf8, outErrorCap)
}

PHOS_API int32_t phos_render_thumbnail_bgra8(
    PhosEngineHandle engine,
    PhosImageHandle image,
    const char* paramsJsonUtf8,
    int32_t maxEdge,
    int32_t* outWidth,
    int32_t* outHeight,
    uint8_t* outBgraBuffer,
    int32_t maxByteCount,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (!engine || !image) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid handle");
        return 1;
    }
    PHOS_CAPI_TRY_BEGIN
    auto* eng = static_cast<RenderEngine*>(engine);
    auto* asset = static_cast<ImageAsset*>(image);
    EditParams params = EditParams::fromJson(paramsJsonUtf8 ? paramsJsonUtf8 : "");
    int w = 0, h = 0;
    std::vector<uint8_t> buf;
    std::string err;
    if (!eng->renderThumbnailBgra8(*asset, params, maxEdge, w, h, buf, err)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 2;
    }
    if (outWidth) *outWidth = w;
    if (outHeight) *outHeight = h;
    if (outBgraBuffer) {
        const uint64_t needed = static_cast<uint64_t>(std::max(0, w)) * static_cast<uint64_t>(std::max(0, h)) * 4ULL;
        if (maxByteCount < 0 || static_cast<uint64_t>(maxByteCount) < needed || buf.size() < needed) {
            writeOutStr(outErrorUtf8, outErrorCap, "Thumbnail buffer too small");
            return 3;
        }
        std::memcpy(outBgraBuffer, buf.data(), static_cast<size_t>(needed));
    }
    return 0;
    PHOS_CAPI_TRY_END_ERR(outErrorUtf8, outErrorCap)
}

PHOS_API int32_t phos_render_preview_rgba8(
    PhosEngineHandle engine,
    PhosImageHandle image,
    const char* paramsJsonUtf8,
    int32_t fullRes,
    int32_t interactiveDraft,
    int32_t cropMode,
    int32_t beforeOriginal,
    int32_t lensCompare,
    int32_t splitComparison,
    float splitPosition,
    int32_t clippingOverlay,
    const char* softProofJsonUtf8,
    const char* maskOverlayIdUtf8,
    int32_t* outWidth,
    int32_t* outHeight,
    uint8_t* outRgbaBuffer,
    int32_t maxByteCount,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (!engine || !image) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid handle");
        return 1;
    }
    PHOS_CAPI_TRY_BEGIN
    auto* eng = static_cast<RenderEngine*>(engine);
    auto* asset = static_cast<ImageAsset*>(image);
    EditParams params = EditParams::fromJson(paramsJsonUtf8 ? paramsJsonUtf8 : "");
    RenderOptions opts{};
    opts.forExport = false;
    opts.fullRes = fullRes != 0;
    opts.isInteractiveDraft = interactiveDraft != 0;
    opts.cropMode = cropMode != 0;
    opts.beforeOriginal = beforeOriginal != 0;
    opts.lensCompare = lensCompare != 0;
    opts.splitComparison = splitComparison != 0;
    opts.splitPosition = splitPosition;
    opts.clippingOverlay = (clippingOverlay & 1) != 0;
    opts.depthOverlay = (clippingOverlay & 2) != 0;
    if (softProofJsonUtf8 && *softProofJsonUtf8) {
        opts.softProof = SoftProofConfig::fromJson(softProofJsonUtf8);
    }
    if (maskOverlayIdUtf8 && *maskOverlayIdUtf8) {
        opts.maskOverlayId = maskOverlayIdUtf8;
    }
    int w = 0, h = 0;
    std::vector<uint8_t> buf;
    std::string err;
    if (!eng->renderPreviewRgba8(*asset, params, opts, w, h, buf, err)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 2;
    }
    if (outWidth) *outWidth = w;
    if (outHeight) *outHeight = h;
    if (outRgbaBuffer) {
        const uint64_t needed = static_cast<uint64_t>(std::max(0, w)) * static_cast<uint64_t>(std::max(0, h)) * 4ULL;
        if (maxByteCount < 0 || static_cast<uint64_t>(maxByteCount) < needed || buf.size() < needed) {
            writeOutStr(outErrorUtf8, outErrorCap, "Preview buffer too small");
            return 3;
        }
        std::memcpy(outRgbaBuffer, buf.data(), static_cast<size_t>(needed));
    }
    return 0;
    PHOS_CAPI_TRY_END_ERR(outErrorUtf8, outErrorCap)
}

PHOS_API int32_t phos_render_histogram(
    PhosEngineHandle engine,
    PhosImageHandle image,
    const char* paramsJsonUtf8,
    int32_t* outR256,
    int32_t* outG256,
    int32_t* outB256,
    int32_t* outL256)
{
    if (!engine || !image || !outR256 || !outG256 || !outB256 || !outL256) return 1;
    try {
        auto* eng = static_cast<RenderEngine*>(engine);
        auto* asset = static_cast<ImageAsset*>(image);
        EditParams params = EditParams::fromJson(paramsJsonUtf8 ? paramsJsonUtf8 : "");
        std::array<int32_t, 256> r{}, g{}, b{}, l{};
        if (!eng->computeHistogram(*asset, params, r, g, b, l)) return 2;
        std::memcpy(outR256, r.data(), sizeof(r));
        std::memcpy(outG256, g.data(), sizeof(g));
        std::memcpy(outB256, b.data(), sizeof(b));
        std::memcpy(outL256, l.data(), sizeof(l));
        return 0;
    } catch (...) {
        return 99;
    }
}

PHOS_API int32_t phos_sample_depth(PhosEngineHandle engine, PhosImageHandle image, const char* paramsJsonUtf8,
                                 double x, double y, int32_t fullRes, int32_t lensCompare, double* outDepth)
{
    if (!engine || !image || !outDepth) return 1;
    PHOS_CAPI_TRY_BEGIN
    auto* eng = static_cast<RenderEngine*>(engine);
    auto* asset = static_cast<ImageAsset*>(image);
    EditParams params = EditParams::fromJson(paramsJsonUtf8 ? paramsJsonUtf8 : "");
    RenderOptions options{};
    options.fullRes = fullRes != 0;
    options.lensCompare = lensCompare != 0;
    return eng->sampleDepth(*asset, params, options, x, y, *outDepth) ? 0 : 2;
    PHOS_CAPI_TRY_END_RET(99)
}

PHOS_API int32_t phos_sample_color(
    PhosEngineHandle engine,
    PhosImageHandle image,
    const char* paramsJsonUtf8,
    double normX,
    double normY,
    int32_t beforeAdjustments,
    double* outR,
    double* outG,
    double* outB)
{
    if (!engine || !image || !outR || !outG || !outB) return 1;
    PHOS_CAPI_TRY_BEGIN
    auto* eng = static_cast<RenderEngine*>(engine);
    auto* asset = static_cast<ImageAsset*>(image);
    EditParams params = EditParams::fromJson(paramsJsonUtf8 ? paramsJsonUtf8 : "");
    std::array<double, 3> rgb{0.5, 0.5, 0.5};
    std::string err;
    if (!eng->sampleColor(*asset, params, normX, normY, beforeAdjustments != 0, rgb, err)) return 2;
    *outR = rgb[0];
    *outG = rgb[1];
    *outB = rgb[2];
    return 0;
    PHOS_CAPI_TRY_END_RET(99)
}

PHOS_API double phos_auto_straighten(PhosEngineHandle engine, PhosImageHandle image) {
    if (!engine || !image) return 0.0;
    try {
        return static_cast<RenderEngine*>(engine)->autoStraightenDegrees(*static_cast<ImageAsset*>(image));
    } catch (...) {
        return 0.0;
    }
}

PHOS_API int32_t phos_auto_straighten_json(
    PhosEngineHandle engine,
    PhosImageHandle image,
    char* outJsonUtf8,
    int32_t outJsonCap)
{
    if (!engine || !image || !outJsonUtf8 || outJsonCap <= 0) return 1;
    PHOS_CAPI_TRY_BEGIN
    auto res = static_cast<RenderEngine*>(engine)->autoStraightenResult(*static_cast<ImageAsset*>(image));
    nlohmann::json j = {
        {"valid", res.valid},
        {"angle", res.angle},
        {"confidence", res.confidence},
        {"source", res.source}
    };
    std::string s = j.dump();
    writeOutStr(outJsonUtf8, outJsonCap, s);
    return static_cast<int32_t>(s.size()) + 1;
    PHOS_CAPI_TRY_END_RET(0)
}

PHOS_API int32_t phos_upright_solve_json(
    const char* guidesJsonUtf8,
    double width,
    double height,
    int32_t constrainCrop,
    char* outJsonUtf8,
    int32_t outJsonCap)
{
    if (!guidesJsonUtf8 || !outJsonUtf8 || outJsonCap <= 0) return 1;
    PHOS_CAPI_TRY_BEGIN
    auto arr = nlohmann::json::parse(guidesJsonUtf8, nullptr, false);
    std::vector<UprightGuide> guides;
    if (arr.is_array()) {
        for (const auto& item : arr) {
            if (!item.is_object()) continue;
            UprightGuide g;
            g.x0 = item.value("x0", 0.0);
            g.y0 = item.value("y0", 0.0);
            g.x1 = item.value("x1", 0.0);
            g.y1 = item.value("y1", 0.0);
            guides.push_back(g);
        }
    }
    std::string s = GuidedUprightEngine::solveToJson(guides, width, height, constrainCrop != 0);
    writeOutStr(outJsonUtf8, outJsonCap, s);
    return static_cast<int32_t>(s.size()) + 1;
    PHOS_CAPI_TRY_END_RET(0)
}

PHOS_API int32_t phos_auto_tone_json(
    PhosEngineHandle engine,
    PhosImageHandle image,
    const char* forcedSceneUtf8,
    char* outJsonUtf8,
    int32_t outJsonCap)
{
    if (!engine || !image || !outJsonUtf8 || outJsonCap <= 0) return 1;
    PHOS_CAPI_TRY_BEGIN
    std::string res = static_cast<RenderEngine*>(engine)->autoToneJson(
        *static_cast<ImageAsset*>(image), forcedSceneUtf8 ? forcedSceneUtf8 : "");
    writeOutStr(outJsonUtf8, outJsonCap, res);
    return static_cast<int32_t>(res.size()) + 1;
    PHOS_CAPI_TRY_END_RET(0)
}

PHOS_API int32_t phos_clut_list_json(PhosEngineHandle engine, char* outJsonUtf8, int32_t outJsonCap) {
    if (!engine) return 1;
    std::string res = static_cast<RenderEngine*>(engine)->clutLibrary().listNamesJson();
    writeOutStr(outJsonUtf8, outJsonCap, res);
    return static_cast<int32_t>(res.size()) + 1;
}

PHOS_API void phos_clut_reload(PhosEngineHandle engine) {
    if (engine) static_cast<RenderEngine*>(engine)->clutLibrary().invalidate();
}

PHOS_API int32_t phos_clut_import(
    PhosEngineHandle engine,
    const char* sourcePathUtf8,
    char* outNameUtf8,
    int32_t outNameCap,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (!engine || !sourcePathUtf8 || !*sourcePathUtf8) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid CLUT import arguments");
        return 1;
    }
    auto* eng = static_cast<RenderEngine*>(engine);
    std::string relName, err;
    if (!eng->clutLibrary().importLutFile(utf8ToPath(sourcePathUtf8), relName, err)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 2;
    }
    writeOutStr(outNameUtf8, outNameCap, relName);
    return 0;
}

PHOS_API int32_t phos_dcp_list_json(PhosEngineHandle engine, char* outJsonUtf8, int32_t outJsonCap) {
    if (!engine) return 1;
    std::string res = static_cast<RenderEngine*>(engine)->dcpEngine().listProfilesJson();
    writeOutStr(outJsonUtf8, outJsonCap, res);
    return static_cast<int32_t>(res.size()) + 1;
}

PHOS_API int32_t phos_dcp_import(
    PhosEngineHandle engine,
    const char* sourcePathUtf8,
    char* outProfileIdUtf8,
    int32_t outProfileIdCap,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (!engine || !sourcePathUtf8 || !*sourcePathUtf8) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid DCP import arguments");
        return 1;
    }
    auto* eng = static_cast<RenderEngine*>(engine);
    std::string id, err;
    if (!eng->dcpEngine().importDcpFile(utf8ToPath(sourcePathUtf8), id, err)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 2;
    }
    writeOutStr(outProfileIdUtf8, outProfileIdCap, id);
    return 0;
}

PHOS_API int32_t phos_icc_list_json(PhosEngineHandle engine, char* outJsonUtf8, int32_t outJsonCap) {
    if (!engine) return 1;
    std::string res = static_cast<RenderEngine*>(engine)->softProofEngine().listProfilesJson();
    writeOutStr(outJsonUtf8, outJsonCap, res);
    return static_cast<int32_t>(res.size()) + 1;
}

PHOS_API int32_t phos_icc_import(
    PhosEngineHandle engine,
    const char* sourcePathUtf8,
    char* outProfileIdUtf8,
    int32_t outProfileIdCap,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (!engine || !sourcePathUtf8 || !*sourcePathUtf8) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid ICC import arguments");
        return 1;
    }
    auto* eng = static_cast<RenderEngine*>(engine);
    std::string id, err;
    if (!eng->softProofEngine().importIccFile(utf8ToPath(sourcePathUtf8), id, err)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 2;
    }
    writeOutStr(outProfileIdUtf8, outProfileIdCap, id);
    return 0;
}

PHOS_API int32_t phos_lens_list_json(PhosEngineHandle engine, char* outJsonUtf8, int32_t outJsonCap) {
    if (!engine) return 1;
    std::string res = static_cast<RenderEngine*>(engine)->lensStore().listProfilesJson();
    writeOutStr(outJsonUtf8, outJsonCap, res);
    return static_cast<int32_t>(res.size()) + 1;
}

PHOS_API void phos_lens_reload(PhosEngineHandle engine) {
    if (!engine) return;
    auto* eng = static_cast<RenderEngine*>(engine);
    eng->lensStore().reload(eng->assetsDir() / "LensProfiles", eng->userDataDir() / "LensProfiles");
}

PHOS_API int32_t phos_lens_resolve_json(
    PhosEngineHandle engine,
    const char* profileIdUtf8,
    double focal,
    double aperture,
    double distance,
    double cameraCrop,
    char* outJsonUtf8,
    int32_t outJsonCap)
{
    if (!engine || !profileIdUtf8) return 1;
    std::string res = static_cast<RenderEngine*>(engine)->lensStore().resolveProfileJson(
        profileIdUtf8, focal, aperture, distance, cameraCrop);
    writeOutStr(outJsonUtf8, outJsonCap, res);
    return static_cast<int32_t>(res.size()) + 1;
}

PHOS_API int32_t phos_lens_auto_match_json(
    PhosEngineHandle engine,
    const char* cameraModelUtf8,
    const char* lensModelUtf8,
    double focal,
    double aperture,
    char* outJsonUtf8,
    int32_t outJsonCap)
{
    if (!engine) return 1;
    std::string res = static_cast<RenderEngine*>(engine)->lensStore().autoMatchJson(
        cameraModelUtf8 ? cameraModelUtf8 : "", lensModelUtf8 ? lensModelUtf8 : "", focal, aperture);
    writeOutStr(outJsonUtf8, outJsonCap, res);
    return static_cast<int32_t>(res.size()) + 1;
}

PHOS_API int32_t phos_lens_import_xml(
    PhosEngineHandle engine,
    const char* xmlPathUtf8,
    int32_t* outImportedCount,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (!engine || !xmlPathUtf8) return 1;
    auto* eng = static_cast<RenderEngine*>(engine);
    int cnt = 0;
    std::string err;
    if (!eng->lensStore().importXmlFile(utf8ToPath(xmlPathUtf8), eng->userDataDir() / "LensProfiles", cnt, err)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 2;
    }
    if (outImportedCount) *outImportedCount = cnt;
    return 0;
}

PHOS_API void phos_clear_stage_cache(PhosEngineHandle engine) {
    if (engine) static_cast<RenderEngine*>(engine)->clearStageCache();
}

PHOS_API void phos_invalidate_ai_mask_cache(PhosEngineHandle engine, PhosImageHandle image) {
    if (engine && image) {
        static_cast<RenderEngine*>(engine)->invalidateAiMaskCache(*static_cast<ImageAsset*>(image));
    }
}

PHOS_API int32_t phos_swapchain_create(
    PhosEngineHandle engine,
    int32_t width,
    int32_t height,
    int32_t preferHdr,
    PhosSwapChainHandle* outSwapChain,
    void** outDxgiSwapChainPtr,
    int32_t* outIsHdrScrgb)
{
    if (!engine || !outSwapChain || !outDxgiSwapChainPtr) return 1;
    auto* eng = static_cast<RenderEngine*>(engine);
    auto sc = std::make_unique<SwapChainPresenter>(eng->gpu());
    if (!sc->initialize(width, height, preferHdr != 0)) return 2;
    *outDxgiSwapChainPtr = sc->dxgiSwapChain();
    if (outIsHdrScrgb) *outIsHdrScrgb = sc->isHdrScrgb() ? 1 : 0;
    *outSwapChain = sc.release();
    return 0;
}

PHOS_API int32_t phos_swapchain_resize(
    PhosEngineHandle engine,
    PhosSwapChainHandle swapChain,
    int32_t width,
    int32_t height,
    float scaleX,
    float scaleY)
{
    if (!engine || !swapChain) return 1;
    auto* eng = static_cast<RenderEngine*>(engine);
    std::lock_guard<std::mutex> lk(eng->gpu().gpuMutex());
    return static_cast<SwapChainPresenter*>(swapChain)->resize(width, height, scaleX, scaleY) ? 0 : 2;
}

PHOS_API int32_t phos_render_to_swapchain(
    PhosEngineHandle engine,
    PhosImageHandle image,
    PhosSwapChainHandle swapChain,
    const char* paramsJsonUtf8,
    int32_t clippingOverlay,
    int32_t edrEnabled,
    float sdrWhiteNitsRatio,
    float normRectX,
    float normRectY,
    float normRectW,
    float normRectH,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    return phos_render_to_swapchain_ex(engine, image, swapChain, paramsJsonUtf8,
                                       0, 0, 0, 0, 0, 0.5f,
                                       clippingOverlay, edrEnabled, sdrWhiteNitsRatio,
                                       normRectX, normRectY, normRectW, normRectH,
                                       nullptr, nullptr, outErrorUtf8, outErrorCap);
}

PHOS_API int32_t phos_render_to_swapchain_v3(
    PhosEngineHandle engine,
    PhosImageHandle image,
    PhosSwapChainHandle swapChain,
    const char* paramsJsonUtf8,
    int32_t fullRes,
    int32_t interactiveDraft,
    int32_t cropMode,
    int32_t beforeOriginal,
    int32_t lensCompare,
    int32_t splitComparison,
    float splitPosition,
    int32_t clippingOverlay,
    const char* softProofJsonUtf8,
    const char* maskOverlayIdUtf8,
    int32_t edrEnabled,
    float sdrWhiteNitsRatio,
    float normRectX,
    float normRectY,
    float normRectW,
    float normRectH,
    int32_t* outRenderedWidth,
    int32_t* outRenderedHeight,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (!engine || !image || !swapChain) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid handle");
        return 1;
    }
    try {
        auto* eng = static_cast<RenderEngine*>(engine);
        auto* asset = static_cast<ImageAsset*>(image);
        auto* sc = static_cast<SwapChainPresenter*>(swapChain);
        EditParams params = EditParams::fromJson(paramsJsonUtf8 ? paramsJsonUtf8 : "");
        RenderOptions opts{};
        opts.forExport = false;
        opts.fullRes = fullRes != 0;
        opts.isInteractiveDraft = interactiveDraft != 0;
        opts.cropMode = cropMode != 0;
        opts.beforeOriginal = beforeOriginal != 0;
        opts.lensCompare = lensCompare != 0;
        opts.splitComparison = splitComparison != 0;
        opts.splitPosition = splitPosition;
        opts.clippingOverlay = (clippingOverlay & 1) != 0;
        opts.depthOverlay = (clippingOverlay & 2) != 0;
        if (softProofJsonUtf8 && *softProofJsonUtf8) {
            opts.softProof = SoftProofConfig::fromJson(softProofJsonUtf8);
        }
        if (maskOverlayIdUtf8 && *maskOverlayIdUtf8) {
            opts.maskOverlayId = maskOverlayIdUtf8;
        }

        GpuTexture tex;
        std::string err;
        if (!eng->renderToGpu(*asset, params, opts, tex, err)) {
            writeOutStr(outErrorUtf8, outErrorCap, err);
            return 2;
        }
        if (outRenderedWidth) *outRenderedWidth = tex.width;
        if (outRenderedHeight) *outRenderedHeight = tex.height;
        std::lock_guard<std::mutex> lk(eng->gpu().gpuMutex());
        bool presented = sc->present(tex, normRectX, normRectY, normRectW, normRectH, edrEnabled != 0, sdrWhiteNitsRatio);
        eng->recycleIfPooled(tex);
        if (!presented) {
            writeOutStr(outErrorUtf8, outErrorCap, "SwapChain Present failed");
            return 3;
        }
        return 0;
    } catch (const std::exception& ex) {
        writeOutStr(outErrorUtf8, outErrorCap, ex.what());
        return 98;
    } catch (...) {
        writeOutStr(outErrorUtf8, outErrorCap, "Unexpected native render exception");
        return 99;
    }
}

PHOS_API int32_t phos_render_to_swapchain_v2(
    PhosEngineHandle engine,
    PhosImageHandle image,
    PhosSwapChainHandle swapChain,
    const char* paramsJsonUtf8,
    int32_t fullRes,
    int32_t interactiveDraft,
    int32_t cropMode,
    int32_t beforeOriginal,
    int32_t lensCompare,
    int32_t splitComparison,
    float splitPosition,
    int32_t clippingOverlay,
    const char* softProofJsonUtf8,
    int32_t edrEnabled,
    float sdrWhiteNitsRatio,
    float normRectX,
    float normRectY,
    float normRectW,
    float normRectH,
    int32_t* outRenderedWidth,
    int32_t* outRenderedHeight,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    return phos_render_to_swapchain_v3(
        engine, image, swapChain, paramsJsonUtf8,
        fullRes, interactiveDraft, cropMode, beforeOriginal, lensCompare, splitComparison, splitPosition,
        clippingOverlay, softProofJsonUtf8, nullptr, edrEnabled, sdrWhiteNitsRatio,
        normRectX, normRectY, normRectW, normRectH,
        outRenderedWidth, outRenderedHeight, outErrorUtf8, outErrorCap);
}

PHOS_API int32_t phos_render_to_swapchain_ex(
    PhosEngineHandle engine,
    PhosImageHandle image,
    PhosSwapChainHandle swapChain,
    const char* paramsJsonUtf8,
    int32_t fullRes,
    int32_t cropMode,
    int32_t beforeOriginal,
    int32_t lensCompare,
    int32_t splitComparison,
    float splitPosition,
    int32_t clippingOverlay,
    int32_t edrEnabled,
    float sdrWhiteNitsRatio,
    float normRectX,
    float normRectY,
    float normRectW,
    float normRectH,
    int32_t* outRenderedWidth,
    int32_t* outRenderedHeight,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    return phos_render_to_swapchain_v2(
        engine, image, swapChain, paramsJsonUtf8,
        fullRes, 0, cropMode, beforeOriginal, lensCompare, splitComparison, splitPosition,
        clippingOverlay, nullptr, edrEnabled, sdrWhiteNitsRatio,
        normRectX, normRectY, normRectW, normRectH,
        outRenderedWidth, outRenderedHeight, outErrorUtf8, outErrorCap);
}

PHOS_API void phos_swapchain_destroy(PhosSwapChainHandle swapChain) {
    delete static_cast<SwapChainPresenter*>(swapChain);
}

PHOS_API int32_t phos_stitch_panorama(
    const char* sourcePathsJsonUtf8,
    const char* destPathUtf8,
    int32_t projection,
    int32_t autoCrop,
    int32_t* outUsedFrames,
    int32_t* outDroppedFrames,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (outUsedFrames) *outUsedFrames = 0;
    if (outDroppedFrames) *outDroppedFrames = 0;
    if (!sourcePathsJsonUtf8 || !destPathUtf8 || projection < 0 || projection > 2) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid panorama settings");
        return 1;
    }
    PHOS_CAPI_TRY_BEGIN
    auto input = nlohmann::json::parse(sourcePathsJsonUtf8, nullptr, false);
    if (!input.is_array()) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid panorama source list");
        return 1;
    }
    std::vector<std::string> paths;
    for (const auto& item : input) {
        if (!item.is_string()) {
            writeOutStr(outErrorUtf8, outErrorCap, "Invalid panorama source path");
            return 1;
        }
        paths.push_back(item.get<std::string>());
    }
    int used = 0, dropped = 0;
    std::string err;
    bool ok = PanoramaEngine::stitchFiles(paths, destPathUtf8, static_cast<PanoramaProjection>(projection),
                                          autoCrop != 0, used, dropped, err);
    if (outUsedFrames) *outUsedFrames = used;
    if (outDroppedFrames) *outDroppedFrames = dropped;
    if (!ok) writeOutStr(outErrorUtf8, outErrorCap, err);
    return ok ? 0 : 2;
    PHOS_CAPI_TRY_END_ERR(outErrorUtf8, outErrorCap)
}

PHOS_API int32_t phos_fuse_files(
    const char* sourcePathsJsonUtf8,
    const char* destPathUtf8,
    int32_t mode,
    int32_t alignment,
    int32_t* outFramesUsed,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (outFramesUsed) *outFramesUsed = 0;
    if (!sourcePathsJsonUtf8 || !destPathUtf8 || mode < 0 || mode > 2 || alignment < 0 || alignment > 2) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid photo fusion settings");
        return 1;
    }
    PHOS_CAPI_TRY_BEGIN
    auto input = nlohmann::json::parse(sourcePathsJsonUtf8, nullptr, false);
    if (!input.is_array()) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid photo fusion input");
        return 1;
    }
    std::vector<std::string> paths;
    for (const auto& item : input) {
        if (!item.is_string()) {
            writeOutStr(outErrorUtf8, outErrorCap, "Invalid source path");
            return 1;
        }
        paths.push_back(item.get<std::string>());
    }
    int frames = 0;
    std::string error;
    const bool ok = fuseFiles(paths, destPathUtf8, static_cast<FusionMode>(mode),
                              static_cast<AlignmentMode>(alignment), frames, error);
    if (outFramesUsed) *outFramesUsed = frames;
    if (!ok) writeOutStr(outErrorUtf8, outErrorCap, error);
    return ok ? 0 : 2;
    PHOS_CAPI_TRY_END_ERR(outErrorUtf8, outErrorCap)
}

PHOS_API int32_t phos_export_image(
    PhosEngineHandle engine,
    PhosImageHandle image,
    const char* paramsJsonUtf8,
    const char* exportSettingsJsonUtf8,
    const char* sourcePathUtf8,
    const char* destPathUtf8,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (!engine || !image || !destPathUtf8) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid export arguments");
        return 1;
    }
    PHOS_CAPI_TRY_BEGIN
    auto* eng = static_cast<RenderEngine*>(engine);
    auto* asset = static_cast<ImageAsset*>(image);
    ImageExportOptions options;
    if (exportSettingsJsonUtf8 && *exportSettingsJsonUtf8) {
        auto settings = nlohmann::json::parse(exportSettingsJsonUtf8, nullptr, false);
        if (!settings.is_object()) {
            writeOutStr(outErrorUtf8, outErrorCap, "Invalid export settings JSON");
            return 1;
        }
        try {
            options.quality = settings.value("quality", options.quality);
            options.maxEdge = settings.value("maxEdge", options.maxEdge);
            options.depth = settings.value("depth", options.depth);
            options.hdr = settings.value("exportHDR", options.hdr);
            options.keepAlpha = settings.value("transparentBackground", options.keepAlpha);
            options.foregroundCutout = settings.value("foregroundCutout", options.foregroundCutout);
            options.colorSpace = settings.value("colorSpace", options.colorSpace);
            options.customICCProfilePath = settings.value("customICCProfilePath", options.customICCProfilePath);
            {
                auto u8Icc = (eng->userDataDir() / "ICCProfiles").u8string();
                options.userIccDirectory = std::string(reinterpret_cast<const char*>(u8Icc.data()), u8Icc.size());
            }
            options.stripGPS = settings.value("stripGPS", options.stripGPS);
            options.copyrightText = settings.value("copyrightText", options.copyrightText);
            options.watermarkEnabled = settings.value("watermarkEnabled", options.watermarkEnabled);
            options.watermarkKind = settings.value("watermarkKind", options.watermarkKind);
            options.watermarkText = settings.value("watermarkText", options.watermarkText);
            options.watermarkDarkText = settings.value("watermarkDarkText", options.watermarkDarkText);
            options.watermarkImagePath = settings.value("watermarkImagePath", options.watermarkImagePath);
            if (settings.contains("watermarkPosition")) {
                const auto& wp = settings["watermarkPosition"];
                if (wp.is_number_integer()) options.watermarkPosition = wp.get<int>();
                else if (wp.is_string()) {
                    const auto s = wp.get<std::string>();
                    if (s == "topLeft") options.watermarkPosition = 0;
                    else if (s == "topCenter") options.watermarkPosition = 1;
                    else if (s == "topRight") options.watermarkPosition = 2;
                    else if (s == "middleLeft" || s == "centerLeft") options.watermarkPosition = 3;
                    else if (s == "center" || s == "middleCenter") options.watermarkPosition = 4;
                    else if (s == "middleRight" || s == "centerRight") options.watermarkPosition = 5;
                    else if (s == "bottomLeft") options.watermarkPosition = 6;
                    else if (s == "bottomCenter") options.watermarkPosition = 7;
                    else if (s == "bottomRight") options.watermarkPosition = 8;
                }
            }
            options.watermarkScale = settings.value("watermarkScale", options.watermarkScale);
            options.watermarkOpacity = settings.value("watermarkOpacity", options.watermarkOpacity);
            options.watermarkMargin = settings.value("watermarkMargin", options.watermarkMargin);
            options.watermarkRotation = settings.value("watermarkRotation", options.watermarkRotation);
        } catch (const nlohmann::json::exception&) {
            writeOutStr(outErrorUtf8, outErrorCap, "Invalid export settings values");
            return 1;
        }
    }
    EditParams params = EditParams::fromJson(paramsJsonUtf8 ? paramsJsonUtf8 : "");
    int w = 0, h = 0;
    std::vector<float> buf;
    std::string err;
    if (!eng->renderToReadback(*asset, params, true, false, w, h, buf, err, options.foregroundCutout)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 2;
    }
    std::string backend;
    if (params.superResolution &&
        !phos::ai::upscale2x(eng->userDataDir() / "Models" / "superRes.onnx", buf, w, h, options.maxEdge, backend, err)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 3;
    }
    if (!encodeImageFile(destPathUtf8, sourcePathUtf8 ? sourcePathUtf8 : "", w, h, buf, options, err)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 3;
    }
    std::string depthSrc, retouchSrc;
    {
        std::lock_guard<std::mutex> lk(eng->gpu().gpuMutex());
        depthSrc = asset->depthSource;
        retouchSrc = asset->retouchSource;
    }
    for (const auto* source : {&depthSrc, &retouchSrc}) {
        if (!source->empty()) {
            if (!backend.empty()) backend += ", ";
            backend += *source;
        }
    }
    if (!backend.empty()) writeOutStr(outErrorUtf8, outErrorCap, backend);
    return 0;
    PHOS_CAPI_TRY_END_ERR(outErrorUtf8, outErrorCap)
}

PHOS_API int32_t phos_color_match_json(
    PhosEngineHandle engine,
    PhosImageHandle sourceImage,
    const char* sourceParamsJsonUtf8,
    PhosImageHandle referenceImage,
    const char* referenceParamsJsonUtf8,
    const char* optionsJsonUtf8,
    char* outJsonUtf8,
    int32_t outJsonCap,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (!engine || !sourceImage || !referenceImage || !outJsonUtf8 || outJsonCap <= 0) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid color match arguments");
        return 1;
    }
    PHOS_CAPI_TRY_BEGIN
    auto* eng = static_cast<RenderEngine*>(engine);
    auto* srcAsset = static_cast<ImageAsset*>(sourceImage);
    auto* refAsset = static_cast<ImageAsset*>(referenceImage);

    EditParams srcParams = EditParams::fromJson(sourceParamsJsonUtf8 ? sourceParamsJsonUtf8 : "");
    EditParams refParams = EditParams::fromJson(referenceParamsJsonUtf8 ? referenceParamsJsonUtf8 : "");
    auto opt = phos::ai::ColorMatchOptions::fromJson(optionsJsonUtf8 ? optionsJsonUtf8 : "");

    int sw = 0, sh = 0, rw = 0, rh = 0;
    std::vector<float> sBuf, rBuf;
    std::string err;
    if (!eng->renderToReadback(*srcAsset, srcParams, false, false, sw, sh, sBuf, err, false)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 2;
    }
    if (!eng->renderToReadback(*refAsset, refParams, false, false, rw, rh, rBuf, err, false)) {
        writeOutStr(outErrorUtf8, outErrorCap, err);
        return 2;
    }

    auto result = phos::ai::solveColorMatchJson(sw, sh, sBuf, rw, rh, rBuf, srcParams, opt);
    writeOutStr(outJsonUtf8, outJsonCap, result);
    return 0;
    PHOS_CAPI_TRY_END_ERR(outErrorUtf8, outErrorCap)
}

PHOS_API int32_t phos_cull_analyze_file_json(
    const char* filePathUtf8,
    char* outJsonUtf8,
    int32_t outJsonCap,
    char* outErrorUtf8,
    int32_t outErrorCap)
{
    if (!filePathUtf8 || !*filePathUtf8 || !outJsonUtf8 || outJsonCap <= 0) {
        writeOutStr(outErrorUtf8, outErrorCap, "Invalid culling arguments");
        return 1;
    }
    PHOS_CAPI_TRY_BEGIN
    std::string err;
    auto result = phos::ai::analyzeCullingFileJson(filePathUtf8, err);
    if (result.empty()) {
        writeOutStr(outErrorUtf8, outErrorCap, err.empty() ? "Smart culling failed" : err);
        return 2;
    }
    writeOutStr(outJsonUtf8, outJsonCap, result);
    return 0;
    PHOS_CAPI_TRY_END_ERR(outErrorUtf8, outErrorCap)
}

} // extern "C"
