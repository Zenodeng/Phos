#pragma once

#include <string>
#include <vector>

namespace phos::core {

enum class FusionMode { Average, Exposure, Denoise };
enum class AlignmentMode { None, Translation, Perspective };

bool fuseFiles(const std::vector<std::string>& sourcePaths, const std::string& destination,
               FusionMode mode, AlignmentMode alignment, int& framesUsed, std::string& error);

} // namespace phos::core
