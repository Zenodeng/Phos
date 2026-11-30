#pragma once
#include <filesystem>
#include <string>
#include <vector>

namespace phos::ai {

// 5th optional AIModelHub slot ("denoise.onnx"): applies neural tiled denoise in sRGB space
// using DirectML with CPU fallback, then blends linearly back according to strength [0..1] & detailPreserve [0..1].
// Returns true ONLY if the model exists and succeeds; returns false cleanly so GPU raw_denoise_apply runs as fallback.
bool applyNeuralDenoiseOnnx(const std::filesystem::path& modelPath, int width, int height,
                            std::vector<float>& rgbaLinear, double strength01, double detailPreserve01,
                            std::string& backend, std::string& error);

} // namespace phos::ai
