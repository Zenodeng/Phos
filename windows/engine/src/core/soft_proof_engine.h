#pragma once
#include "gpu/d3d11_context.h"
#include <cstdint>
#include <filesystem>
#include <list>
#include <mutex>
#include <string>
#include <vector>

namespace phos::core {

struct SoftProofConfig {
    bool enabled = false;
    std::string profileId = "sRGB"; // "sRGB" | "displayP3" | "adobeRGB" | "genericCMYK" | imported .icc/.icm filename
    std::string intent = "perceptual"; // "perceptual" | "relativeColorimetric"
    bool simulatePaperAndInk = false;
    bool gamutWarning = false;

    static SoftProofConfig fromJson(const std::string& jsonUtf8);
};

class SoftProofEngine {
public:
    static constexpr int kCubeDim = 33;

    void setIccDirectory(const std::filesystem::path& dir);
    const std::filesystem::path& iccDirectory() const { return iccDir_; }

    std::string listProfilesJson();
    bool importIccFile(const std::filesystem::path& sourcePath, std::string& outProfileId, std::string& outError);

    // Builds a 33^3 linear-domain soft-proofing 3D LUT using LittleCMS 2 (MIT).
    bool buildProofCubeRgba32f(const SoftProofConfig& config, std::vector<float>& outRgba32f);

    ID3D11ShaderResourceView* getOrUploadTexture3D(gpu::D3D11Context& gpu, const SoftProofConfig& config);
    void clearCache();

    // Converts linear RGBA32F pixels into a custom ICC profile's RGB/Gray encoding using LittleCMS 2,
    // returning raw ICC profile bytes for container embedding.
    static bool convertLinearRgbaToCustomIcc(const float* rgbaLinear, int width, int height,
                                             const std::filesystem::path& iccPath,
                                             int bitDepth, bool keepAlpha,
                                             std::vector<uint8_t>& outIccBytes,
                                             std::vector<uint8_t>& outEncodedPixels,
                                             int& outChannels,
                                             std::string& outError);

private:
    struct GpuCubeEntry {
        Microsoft::WRL::ComPtr<ID3D11Texture3D> texture;
        Microsoft::WRL::ComPtr<ID3D11ShaderResourceView> srv;
    };

    std::filesystem::path iccDir_;
    std::mutex mutex_;
    std::list<std::pair<std::string, GpuCubeEntry>> gpuCubeLru_;
    static constexpr size_t kMaxGpuCubes = 16;
};

} // namespace phos::core
