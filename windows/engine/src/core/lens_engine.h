#pragma once
#include "core/edit_params.h"
#include "gpu/shader_uniforms.h"
#include <filesystem>
#include <mutex>
#include <string>
#include <unordered_map>
#include <vector>

namespace phos::core {

struct LensProfile {
    std::string id;
    std::string maker;
    std::string model;
    std::string mount;
    double crop = 1.0;
    std::vector<DistortionModel> distortions;
    std::vector<TCAModel> tcas;
    std::vector<VignettingModel> vignettings;

    std::string title() const { return maker.empty() ? model : (maker + " " + model); }
    LensCorrection resolve(double focal, double aperture, double distance, double cameraCrop, const std::string& method = "manual") const;
};

class LensProfileStore {
public:
    bool reload(const std::filesystem::path& bundledDir, const std::filesystem::path& userDir);
    bool importXmlFile(const std::filesystem::path& xmlPath, const std::filesystem::path& userDir,
                       int& outAddedOrUpdated, std::string& outError);

    size_t profileCount();
    std::string listProfilesJson();
    std::string resolveProfileJson(const std::string& profileId, double focal, double aperture,
                                   double distance, double cameraCrop, const std::string& method = "manual");
    std::string autoMatchJson(const std::string& cameraModel, const std::string& lensModel,
                              double focal, double aperture);

    static double computeAutoCropScale(const LensCorrection& lc);
    static gpu::LensUniforms buildUniforms(const LensCorrection& lc, int width, int height);

private:
    bool parseXmlFile(const std::filesystem::path& filePath, std::vector<LensProfile>& outProfiles,
                      std::unordered_map<std::string, double>& outCameras, std::string& outError);

    std::mutex mutex_;
    std::vector<LensProfile> profiles_;
    std::unordered_map<std::string, double> cameras_;
};

} // namespace phos::core
