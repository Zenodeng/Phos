#pragma once
#include <string>
#include <vector>

namespace phos::ai {

// Computes sharpnessScore, exposureScore, overallScore, isBlurry, eyesClosed, faceCount,
// coarse semantic tags, 64-bit dHash hex ("featureHex"), and 24-bin color histogram ("colorHist").
std::string analyzeCullingImageJson(int width, int height, const std::vector<float>& rgbaLinear);

// Convenience wrapper decoding any supported photo file directly into fast downscaled proxy & analyzing it.
std::string analyzeCullingFileJson(const std::string& filePathUtf8, std::string& outError);

} // namespace phos::ai
