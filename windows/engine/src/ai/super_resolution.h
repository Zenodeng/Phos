#pragma once

#include <filesystem>
#include <string>
#include <vector>

namespace phos::ai {

// Source and destination pixels are linear sRGB RGBA, including HDR highlight headroom.
bool upscale2x(const std::filesystem::path& modelPath, std::vector<float>& pixels, int& width, int& height,
               int maxEdge, std::string& backend, std::string& error);

} // namespace phos::ai
