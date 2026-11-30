#pragma once
#include <cstdint>
#include <string>
#include <vector>

namespace phos::io {

struct DecodedImage {
    int width = 0;
    int height = 0;
    bool isRaw = false;
    bool hasDisparity = false;
    float iso = 0.0f;
    float shutterSeconds = 0.0f;
    float aperture = 0.0f;
    float focalLengthMm = 0.0f;
    std::string cameraMake;
    std::string cameraModel;
    std::string lensModel;
    std::vector<float> rgbaLinear; // RGBA32F extended linear sRGB, top-left origin
    int depthWidth = 0;
    int depthHeight = 0;
    std::vector<float> depth; // Optional normalized map, zero near and one far, top-left origin.
};

bool isRawExtension(const std::string& utf8Path);
bool decodeImageFile(const std::string& utf8Path, bool rawEmbeddedLens, DecodedImage& outImg, std::string& outError);
bool decodeImageFile(const std::string& utf8Path, bool rawEmbeddedLens, int libRawHighlightMode, DecodedImage& outImg, std::string& outError);

} // namespace phos::io
