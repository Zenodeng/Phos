#pragma once
#include "gpu/d3d11_context.h"
#include <d3d11_4.h>
#include <wrl/client.h>
#include <array>
#include <filesystem>
#include <list>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace phos::core {

struct ClutTable3D {
    int size = 64; // always resampled to 64^3 RGBA32F
    std::vector<float> rgba32f; // 64*64*64*4, RGB indexed as (r + g*64 + b*64*64)
};

class ClutLibrary {
public:
    void setSearchDirectories(std::vector<std::filesystem::path> dirs);
    void invalidate();
    void clearGpuCache();

    std::vector<std::string> listNames();
    std::string listNamesJson();
    bool importLutFile(const std::filesystem::path& sourcePath, std::string& outRelativeName, std::string& outError);

    ID3D11ShaderResourceView* getOrUploadTexture3D(gpu::D3D11Context& gpu, const std::string& name);

    // Public helpers for deterministic testing
    static bool loadCubeFile(const std::filesystem::path& path, ClutTable3D& outTable, std::string& outError);
    static bool loadHaldImageFile(const std::filesystem::path& path, ClutTable3D& outTable, std::string& outError);
    static ClutTable3D resampleTo64(const std::vector<float>& srcRgb, int n,
                                    const std::array<float, 3>& domMin = {0.0f, 0.0f, 0.0f},
                                    const std::array<float, 3>& domMax = {1.0f, 1.0f, 1.0f});

private:
    void ensureScanned();

    struct Entry {
        std::string name;
        std::filesystem::path path;
        bool loadFailed = false;
    };

    struct GpuCubeEntry {
        Microsoft::WRL::ComPtr<ID3D11Texture3D> tex3d;
        Microsoft::WRL::ComPtr<ID3D11ShaderResourceView> srv;
    };

    std::mutex mutex_;
    std::vector<std::filesystem::path> dirs_;
    bool scanned_ = false;
    std::vector<std::string> orderedNames_;
    std::unordered_map<std::string, Entry> entries_;
    std::list<std::pair<std::string, GpuCubeEntry>> gpuLru_;
    static constexpr size_t kMaxGpuCluts = 24;
};

} // namespace phos::core
