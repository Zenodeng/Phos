#pragma once
#include "core/clut_library.h"
#include "core/dcp_profile_engine.h"
#include "core/edit_params.h"
#include "core/geometry_engine.h"
#include "core/lens_engine.h"
#include "core/soft_proof_engine.h"
#include "gpu/d3d11_context.h"
#include "gpu/d3d11_pipeline.h"
#include "io/raw_decoder.h"
#include <array>
#include <filesystem>
#include <memory>
#include <string>
#include <unordered_map>
#include <vector>

namespace phos::core {

struct CachedMatteTexture {
    std::string key;
    gpu::GpuTexture texture;
};

struct ImageAsset {
    std::string depthKey;
    gpu::GpuTexture depth;
    std::string depthRawKey;
    gpu::GpuTexture depthRaw;
    std::string depthSource;
    std::string automaticDepthSource;
    std::string portraitKey;
    gpu::GpuTexture portrait;
    std::string skyKey;
    gpu::GpuTexture sky;
    std::string subjectKey;
    gpu::GpuTexture subject;
    std::array<CachedMatteTexture, 8> portraitParts;
    std::unordered_map<std::string, gpu::GpuTexture> compiledMaskMatteCache;
    std::unordered_map<std::string, gpu::GpuTexture> brushTextureCache;
    std::string autoMaskGuideKey;
    int autoMaskGuideSide = 0;
    std::vector<float> autoMaskGuideSrgb;
    std::string globalStageKey;
    gpu::GpuTexture globalStageTex;
    gpu::GpuTexture retouched;
    std::string retouchKey;
    std::vector<RetouchRegion> retouchEdits;
    std::string retouchSource;
    std::string cachedRetouchSource;
    std::string denoiseKey;
    gpu::GpuTexture denoisedTex;

    io::DecodedImage decoded;
    gpu::GpuTexture gpuSource;
    gpu::GpuTexture gpuProxy;
    gpu::GpuTexture gpuDraftProxy;
    gpu::GpuTexture gpuHistProxy;
    std::vector<float> proxyLinear;
    std::vector<float> draftLinear;
    std::vector<float> histLinear;
    int proxyWidth = 0;
    int proxyHeight = 0;
    int draftWidth = 0;
    int draftHeight = 0;
    int histWidth = 0;
    int histHeight = 0;
    bool gpuUploaded = false;
    bool proxyUploaded = false;
    bool draftUploaded = false;
    bool histUploaded = false;
};

struct RenderOptions {
    bool forExport = false;
    bool fullRes = false;
    bool isInteractiveDraft = false;
    bool forHistogram = false;
    bool clippingOverlay = false;
    bool depthOverlay = false;
    bool foregroundCutout = false;
    bool cropMode = false;
    bool beforeOriginal = false;
    bool lensCompare = false;
    bool splitComparison = false;
    double splitPosition = 0.5;
    SoftProofConfig softProof{};
    std::string maskOverlayId;
};

std::string geometryCacheKey(const gpu::GpuTexture& geometry, const EditParams& params, const RenderOptions& options);
std::string matteGeometryCacheKey(const EditParams& params, const RenderOptions& options);

class RenderEngine {
public:
    bool initialize(const std::filesystem::path& shaderDir, const std::filesystem::path& assetsDir, std::string& outError);
    void shutdown();

    gpu::D3D11Context& gpu() { return gpu_; }
    gpu::D3D11Pipeline& pipeline() { return *pipeline_; }
    ClutLibrary& clutLibrary() { return clutLib_; }
    DcpProfileEngine& dcpEngine() { return dcpEngine_; }
    SoftProofEngine& softProofEngine() { return softProofEngine_; }
    LensProfileStore& lensStore() { return lensStore_; }
    const std::filesystem::path& assetsDir() const { return assetsDir_; }
    std::filesystem::path userDataDir() const;

    bool uploadAssetIfNeeded(ImageAsset& asset, bool preferProxy, bool preferDraft = false, bool preferHist = false);

    bool renderToGpu(ImageAsset& asset, const EditParams& params, const RenderOptions& opts,
                     gpu::GpuTexture& outResult, std::string& outError);
    bool renderToGpu(ImageAsset& asset, const EditParams& params, bool forExport, bool clippingOverlay,
                     gpu::GpuTexture& outResult, std::string& outError);

    bool renderToReadback(ImageAsset& asset, const EditParams& params, bool forExport, bool clippingOverlay,
                          int& outW, int& outH, std::vector<float>& outRGBA32F, std::string& outError,
                          bool foregroundCutout = false);

    bool renderThumbnailBgra8(ImageAsset& asset, const EditParams& params, int maxEdge,
                              int& outW, int& outH, std::vector<uint8_t>& outBgra8, std::string& outError);

    bool renderPreviewRgba8(ImageAsset& asset, const EditParams& params, const RenderOptions& opts,
                            int& outW, int& outH, std::vector<uint8_t>& outRgba8, std::string& outError);

    bool sampleColor(ImageAsset& asset, const EditParams& params, double normX, double normY,
                     bool beforeAdjustments, std::array<double, 3>& outRgbLinear, std::string& outError);

    bool sampleDepth(ImageAsset& asset, const EditParams& params, const RenderOptions& options,
                     double x, double y, double& value);
    AutoStraightenResult autoStraightenResult(ImageAsset& asset);
    double autoStraightenDegrees(ImageAsset& asset);
    std::string autoToneJson(ImageAsset& asset, const std::string& forcedScene = "");

    bool computeHistogram(ImageAsset& asset, const EditParams& params,
                          std::array<int32_t, 256>& r, std::array<int32_t, 256>& g,
                          std::array<int32_t, 256>& b, std::array<int32_t, 256>& l);
    void clearStageCache();
    void invalidateAiMaskCache(ImageAsset& asset);
    void recycleIfPooled(gpu::GpuTexture& tex);

private:
    bool resolveDepth(ImageAsset& asset, const gpu::GpuTexture& geometry, const RenderOptions& options,
                      const EditParams& params, gpu::GpuTexture& map, std::string& error);
    bool applyBokeh(ImageAsset& asset, const gpu::GpuTexture& geometry, const RenderOptions& options,
                    const EditParams& params, gpu::GpuTexture& image, std::string& error);
    bool applyRetouch(ImageAsset& asset, const EditParams& params, const RenderOptions& options,
                      gpu::GpuTexture& image, std::string& error);
    bool applyLocalMasks(ImageAsset& asset, const gpu::GpuTexture& geometry, const RenderOptions& options,
                         const EditParams& params, gpu::GpuTexture& image, std::string& error);
    bool renderColorStages(const gpu::GpuTexture& geomInput, const EditParams& p, bool clippingOverlay,
                           gpu::GpuTexture& outResult, std::string& outError,
                           ImageAsset* cacheAsset = nullptr, const std::string& stageKeyPrefix = "");
    bool buildGeometryInput(ImageAsset& asset, const EditParams& p, const RenderOptions& opts,
                            const gpu::GpuTexture& baseTex, const std::vector<float>* baseLinear,
                            gpu::GpuTexture& outGeom, std::string& outError, bool depth = false);

    static constexpr int kMaxPreviewEdge = 2200;
    static constexpr int kMaxDraftEdge = 1200;
    static constexpr int kMaxHistEdge = 384;
    gpu::D3D11Context gpu_;
    std::unique_ptr<gpu::D3D11Pipeline> pipeline_;
    ClutLibrary clutLib_;
    DcpProfileEngine dcpEngine_;
    SoftProofEngine softProofEngine_;
    LensProfileStore lensStore_;
    std::filesystem::path assetsDir_;
};

} // namespace phos::core
