#pragma once
#include <string>
#include <vector>

namespace phos::core {

enum class PanoramaProjection {
    Cylindrical = 0,
    Planar = 1,
    Spherical = 2
};

struct PanoramaStitchResult {
    int width = 0;
    int height = 0;
    int usedFrames = 0;
    int droppedFrames = 0;
    std::vector<float> rgbaLinear; // RGBA32F linear sRGB
};

class PanoramaEngine {
public:
    // In-memory stitching entry point (used by tests and file wrapper).
    static bool stitchFrames(const std::vector<std::vector<float>>& framesRgbaLinear,
                             const std::vector<std::pair<int, int>>& frameSizes,
                             const std::vector<double>& focal35Samples,
                             PanoramaProjection projection,
                             bool autoCrop,
                             PanoramaStitchResult& outResult,
                             std::string& outError);

    // End-to-end file stitching: decodes source images, stitches, and writes 16-bit TIFF to destination.
    static bool stitchFiles(const std::vector<std::string>& sourcePaths,
                            const std::string& destinationPath,
                            PanoramaProjection projection,
                            bool autoCrop,
                            int& outUsedFrames,
                            int& outDroppedFrames,
                            std::string& outError);
};

} // namespace phos::core
