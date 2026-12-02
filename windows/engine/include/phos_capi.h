#pragma once
#include <stdint.h>

#ifdef _WIN32
  #ifdef PHOS_ENGINE_EXPORTS
    #define PHOS_API __declspec(dllexport)
  #else
    #define PHOS_API __declspec(dllimport)
  #endif
#else
  #define PHOS_API
#endif

#ifdef __cplusplus
extern "C" {
#endif

typedef void* PhosEngineHandle;
typedef void* PhosImageHandle;
typedef void* PhosSwapChainHandle;

typedef struct PhosImageInfo {
    int32_t width;
    int32_t height;
    int32_t isRaw;
    int32_t hasDisparity;
    float iso;
    float shutterSeconds;
    float aperture;
    float focalLengthMm;
    char cameraMake[64];
    char cameraModel[96];
    char lensModel[128];
} PhosImageInfo;

PHOS_API PhosEngineHandle phos_engine_create(const char* shaderDirUtf8, const char* assetsDirUtf8);
PHOS_API void phos_engine_destroy(PhosEngineHandle engine);

PHOS_API int32_t phos_engine_self_test(PhosEngineHandle engine, char* outReportUtf8, int32_t outReportCap);
PHOS_API int32_t phos_gpu_verify_all_kernels(PhosEngineHandle engine, char* outErrorUtf8, int32_t outErrorCap);

PHOS_API int32_t phos_image_open(
    PhosEngineHandle engine,
    const char* filePathUtf8,
    int32_t rawEmbeddedLensCorrection,
    PhosImageHandle* outImage,
    PhosImageInfo* outInfo,
    char* outErrorUtf8,
    int32_t outErrorCap);

PHOS_API int32_t phos_image_open_ex(
    PhosEngineHandle engine,
    const char* filePathUtf8,
    int32_t rawEmbeddedLensCorrection,
    int32_t libRawHighlightMode,
    PhosImageHandle* outImage,
    PhosImageInfo* outInfo,
    char* outErrorUtf8,
    int32_t outErrorCap);

PHOS_API int32_t phos_image_create_rgba32f(
    PhosEngineHandle engine,
    int32_t width,
    int32_t height,
    const float* rgbaFloatPixels,
    PhosImageHandle* outImage);

PHOS_API void phos_image_get_info(PhosImageHandle image, PhosImageInfo* outInfo);
PHOS_API void phos_image_release(PhosImageHandle image);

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
    int32_t outErrorCap);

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
    int32_t outErrorCap);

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
    int32_t outErrorCap);

PHOS_API int32_t phos_render_histogram(
    PhosEngineHandle engine,
    PhosImageHandle image,
    const char* paramsJsonUtf8,
    int32_t* outR256,
    int32_t* outG256,
    int32_t* outB256,
    int32_t* outL256);

PHOS_API int32_t phos_sample_depth(PhosEngineHandle engine, PhosImageHandle image, const char* paramsJsonUtf8,
                                 double x, double y, int32_t fullRes, int32_t lensCompare, double* outDepth);

PHOS_API int32_t phos_sample_color(
    PhosEngineHandle engine,
    PhosImageHandle image,
    const char* paramsJsonUtf8,
    double normX,
    double normY,
    int32_t beforeAdjustments,
    double* outR,
    double* outG,
    double* outB);

PHOS_API double phos_auto_straighten(PhosEngineHandle engine, PhosImageHandle image);

PHOS_API int32_t phos_auto_straighten_json(
    PhosEngineHandle engine,
    PhosImageHandle image,
    char* outJsonUtf8,
    int32_t outJsonCap);

PHOS_API int32_t phos_upright_solve_json(
    const char* guidesJsonUtf8,
    double width,
    double height,
    int32_t constrainCrop,
    char* outJsonUtf8,
    int32_t outJsonCap);

PHOS_API int32_t phos_auto_tone_json(
    PhosEngineHandle engine,
    PhosImageHandle image,
    const char* forcedSceneUtf8,
    char* outJsonUtf8,
    int32_t outJsonCap);

PHOS_API int32_t phos_clut_list_json(
    PhosEngineHandle engine,
    char* outJsonUtf8,
    int32_t outJsonCap);

PHOS_API void phos_clut_reload(PhosEngineHandle engine);

PHOS_API int32_t phos_clut_import(
    PhosEngineHandle engine,
    const char* sourcePathUtf8,
    char* outNameUtf8,
    int32_t outNameCap,
    char* outErrorUtf8,
    int32_t outErrorCap);

PHOS_API int32_t phos_dcp_list_json(
    PhosEngineHandle engine,
    char* outJsonUtf8,
    int32_t outJsonCap);

PHOS_API int32_t phos_dcp_import(
    PhosEngineHandle engine,
    const char* sourcePathUtf8,
    char* outProfileIdUtf8,
    int32_t outProfileIdCap,
    char* outErrorUtf8,
    int32_t outErrorCap);

PHOS_API int32_t phos_icc_list_json(
    PhosEngineHandle engine,
    char* outJsonUtf8,
    int32_t outJsonCap);

PHOS_API int32_t phos_icc_import(
    PhosEngineHandle engine,
    const char* sourcePathUtf8,
    char* outProfileIdUtf8,
    int32_t outProfileIdCap,
    char* outErrorUtf8,
    int32_t outErrorCap);

PHOS_API int32_t phos_lens_list_json(
    PhosEngineHandle engine,
    char* outJsonUtf8,
    int32_t outJsonCap);

PHOS_API void phos_lens_reload(PhosEngineHandle engine);

PHOS_API int32_t phos_lens_resolve_json(
    PhosEngineHandle engine,
    const char* profileIdUtf8,
    double focal,
    double aperture,
    double distance,
    double cameraCrop,
    char* outJsonUtf8,
    int32_t outJsonCap);

PHOS_API int32_t phos_lens_auto_match_json(
    PhosEngineHandle engine,
    const char* cameraModelUtf8,
    const char* lensModelUtf8,
    double focal,
    double aperture,
    char* outJsonUtf8,
    int32_t outJsonCap);

PHOS_API int32_t phos_lens_import_xml(
    PhosEngineHandle engine,
    const char* xmlPathUtf8,
    int32_t* outImportedCount,
    char* outErrorUtf8,
    int32_t outErrorCap);

PHOS_API void phos_clear_stage_cache(PhosEngineHandle engine);
PHOS_API void phos_invalidate_ai_mask_cache(PhosEngineHandle engine, PhosImageHandle image);

PHOS_API int32_t phos_swapchain_create(
    PhosEngineHandle engine,
    int32_t width,
    int32_t height,
    int32_t preferHdr,
    PhosSwapChainHandle* outSwapChain,
    void** outDxgiSwapChainPtr,
    int32_t* outIsHdrScrgb);

PHOS_API int32_t phos_swapchain_resize(
    PhosEngineHandle engine,
    PhosSwapChainHandle swapChain,
    int32_t width,
    int32_t height,
    float scaleX,
    float scaleY);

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
    int32_t outErrorCap);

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
    int32_t clippingOverlay, // Bit 0: clipping warning; bit 1: preview depth map.

    int32_t edrEnabled,
    float sdrWhiteNitsRatio,
    float normRectX,
    float normRectY,
    float normRectW,
    float normRectH,
    int32_t* outRenderedWidth,
    int32_t* outRenderedHeight,
    char* outErrorUtf8,
    int32_t outErrorCap);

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
    int32_t outErrorCap);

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
    int32_t outErrorCap);

PHOS_API void phos_swapchain_destroy(PhosSwapChainHandle swapChain);

PHOS_API int32_t phos_fuse_files(
    const char* sourcePathsJsonUtf8,
    const char* destPathUtf8,
    int32_t mode,
    int32_t alignment,
    int32_t* outFramesUsed,
    char* outErrorUtf8,
    int32_t outErrorCap);

PHOS_API int32_t phos_stitch_panorama(
    const char* sourcePathsJsonUtf8,
    const char* destPathUtf8,
    int32_t projection,
    int32_t autoCrop,
    int32_t* outUsedFrames,
    int32_t* outDroppedFrames,
    char* outErrorUtf8,
    int32_t outErrorCap);

PHOS_API int32_t phos_export_image(
    PhosEngineHandle engine,
    PhosImageHandle image,
    const char* paramsJsonUtf8,
    const char* exportSettingsJsonUtf8,
    const char* sourcePathUtf8,
    const char* destPathUtf8,
    char* outErrorUtf8,
    int32_t outErrorCap);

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
    int32_t outErrorCap);

PHOS_API int32_t phos_cull_analyze_file_json(
    const char* filePathUtf8,
    char* outJsonUtf8,
    int32_t outJsonCap,
    char* outErrorUtf8,
    int32_t outErrorCap);

#ifdef __cplusplus
}
#endif
