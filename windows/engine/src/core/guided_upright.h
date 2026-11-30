#pragma once
#include "core/edit_params.h"
#include <array>
#include <opencv2/core.hpp>
#include <optional>
#include <string>
#include <vector>

namespace phos::core {

struct UprightSolution {
    // Row-major 3x3 homographies in Y-up pixel coordinates (matching upstream Core Image GuidedUprightEngine)
    std::array<double, 9> homography{1, 0, 0, 0, 1, 0, 0, 0, 1};
    std::array<double, 9> inverseHomography{1, 0, 0, 0, 1, 0, 0, 0, 1};
    double cropX = 0.0;
    double cropY = 0.0;
    double cropW = 0.0;
    double cropH = 0.0;
    double outputWidth = 0.0;
    double outputHeight = 0.0;
    double sourceWidth = 0.0;
    double sourceHeight = 0.0;

    // Normalized Y-up [0..1] conversions matching GuidedUprightEngine.swift
    std::array<double, 2> mapSourceNormalizedToOutput(double nx, double ny) const;
    std::array<double, 2> mapOutputNormalizedToSource(double nx, double ny) const;
};

class GuidedUprightEngine {
public:
    static std::optional<UprightSolution> solve(const std::vector<UprightGuide>& guides,
                                                double width, double height,
                                                bool constrainCrop = true);

    // Converts solution inverseHomography (Y-up pixels) into a 3x3 CV_64F matrix mapping
    // upright output normalized Y-down [0,1] -> oriented source normalized Y-down [0,1] for geometry_warp.hlsl.
    static cv::Mat buildNormalizedYDownInverseHomography(const UprightSolution& sol);

    // Serializes the solution and mapped guide endpoints to JSON for the UI interactive canvas overlay.
    static std::string solveToJson(const std::vector<UprightGuide>& guides,
                                   double width, double height,
                                   bool constrainCrop = true);
};

} // namespace phos::core
