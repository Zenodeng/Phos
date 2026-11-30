#pragma once
#include "gpu/d3d11_context.h"
#include <array>
#include <cstdint>
#include <filesystem>
#include <list>
#include <mutex>
#include <optional>
#include <string>
#include <unordered_map>
#include <vector>

namespace phos::core {

struct DcpCurvePoint {
    double x = 0.0;
    double y = 0.0;
};

struct DcpProfile {
    std::string id;
    std::string name;
    std::string cameraRestriction;
    bool isBuiltin = false;
    int illuminant1 = 17;
    int illuminant2 = 21;
    std::vector<double> colorMatrix1;
    std::vector<double> colorMatrix2;
    std::vector<double> forwardMatrix1;
    std::vector<double> forwardMatrix2;
    std::vector<int> hueSatDims;
    std::vector<float> hueSatData1;
    std::vector<float> hueSatData2;
    std::vector<int> lookTableDims;
    std::vector<float> lookTableData;
    std::vector<DcpCurvePoint> toneCurve;

    bool hasCameraMatrix() const { return forwardMatrix1.size() == 9 || colorMatrix1.size() == 9; }
    bool hasColorLook() const {
        return !hueSatData1.empty() || !lookTableData.empty() || toneCurve.size() >= 2 || hasCameraMatrix();
    }
};

class DcpProfileEngine {
public:
    static constexpr const char* kFlatBuiltinId = "__flat__";
    static constexpr const char* kVividBuiltinId = "__vivid__";
    static constexpr const char* kPortraitBuiltinId = "__portrait__";
    static constexpr int kCubeDim = 33;

    void setProfilesDirectory(const std::filesystem::path& dir);
    const std::filesystem::path& profilesDirectory() const { return profilesDir_; }

    std::string listProfilesJson();
    bool importDcpFile(const std::filesystem::path& sourcePath, std::string& outProfileId, std::string& outError);
    std::optional<DcpProfile> loadProfile(const std::string& id);

    // Parses an Adobe DNG Camera Profile (.dcp) TIFF/IFD binary payload.
    static bool parseDcpBytes(const uint8_t* data, size_t size, const std::string& id,
                              DcpProfile& outProfile, std::string& outError);

    // Builds 33^3 RGBA32F linear-domain LUT data for a built-in or .dcp profile.
    bool buildCubeRgba32f(const std::string& profileId, double amount, double temperatureKelvin,
                          bool inputIsCameraRGB, std::vector<float>& outRgba32f);

    ID3D11ShaderResourceView* getOrUploadTexture3D(gpu::D3D11Context& gpu,
                                                   const std::string& profileId,
                                                   double amount,
                                                   double temperatureKelvin,
                                                   bool inputIsCameraRGB);

    void clearCache();

private:
    struct GpuCubeEntry {
        Microsoft::WRL::ComPtr<ID3D11Texture3D> texture;
        Microsoft::WRL::ComPtr<ID3D11ShaderResourceView> srv;
    };

    static void buildBuiltinCube(int kind, double amount, std::vector<float>& outRgba32f);
    static void buildDcpCube(const DcpProfile& dcp, double amount, double kelvin,
                             bool inputIsCameraRGB, std::vector<float>& outRgba32f);

    std::filesystem::path profilesDir_;
    std::mutex mutex_;
    std::unordered_map<std::string, DcpProfile> parsedCache_;
    std::list<std::pair<std::string, GpuCubeEntry>> gpuCubeLru_;
    static constexpr size_t kMaxGpuCubes = 24;
};

} // namespace phos::core
