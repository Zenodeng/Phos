#pragma once

#include <filesystem>
#include <vector>

namespace phos::ai {

bool portraitMatte(const std::filesystem::path& model, int width, int height, const float* rgba,
                   int& maskWidth, int& maskHeight, std::vector<float>& output);

} // namespace phos::ai
