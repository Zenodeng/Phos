#pragma once

#include <string>
#include <vector>

namespace phos::io {

struct ImageExportOptions {
    double quality = 0.92;
    int maxEdge = 0;
    int depth = 8;
    bool hdr = false;
    bool keepAlpha = false;
    bool foregroundCutout = false;
    std::string colorSpace = "srgb"; // "srgb", "displayP3", "adobeRGB"
    std::string customICCProfilePath;
    std::string userIccDirectory;
    bool stripGPS = false;
    std::string copyrightText;
    bool watermarkEnabled = false;
    std::string watermarkKind = "text"; // "text", "image"
    std::string watermarkText;
    bool watermarkDarkText = false;
    std::string watermarkImagePath;
    int watermarkPosition = 8; // 0..8 (3x3 grid)
    double watermarkScale = 0.18;
    double watermarkOpacity = 0.70;
    double watermarkMargin = 0.03;
    double watermarkRotation = 0.0;
};

bool encodeImageFile(const std::string& path, const std::string& sourcePath, int width, int height,
                     const std::vector<float>& rgbaLinear, const ImageExportOptions& options, std::string& error);

} // namespace phos::io
