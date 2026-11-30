#include "core/render_engine.h"
#include "core/brush_mask.h"
#include "ai/image_map.h"
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <cmath>
#include <iomanip>
#include <sstream>

namespace phos::core {

std::string matteGeometryCacheKey(const EditParams& p, const RenderOptions& options) {
    std::ostringstream key;
    key << std::setprecision(15) << p.rotation << ',' << p.flipped
        << ',' << p.straighten << ',' << p.cropX << ',' << p.cropY << ',' << p.cropW << ',' << p.cropH
        << ',' << p.perspectiveAuto << ',' << p.perspectiveV << ',' << p.perspectiveH
        << ',' << p.uprightConstrainCrop << ',' << p.uprightGuides.size() << ',' << options.cropMode;
    for (const auto& g : p.uprightGuides) {
        key << '|' << g.x0 << ',' << g.y0 << ',' << g.x1 << ',' << g.y1;
    }
    if (!options.lensCompare && p.lensCorrection.valid()) {
        // Use normalized fixed reference size (1000x1000) so lens key is resolution-independent
        const auto u = LensProfileStore::buildUniforms(p.lensCorrection, 1000, 1000);
        key.write(reinterpret_cast<const char*>(&u), sizeof(u));
    }
    return key.str();
}

std::string geometryCacheKey(const gpu::GpuTexture& geometry, const EditParams& p, const RenderOptions& options) {
    std::ostringstream key;
    key << geometry.width << ',' << geometry.height << '|' << matteGeometryCacheKey(p, options);
    return key.str();
}

namespace {

cv::Mat offlineDepth(const cv::Mat& image) {
    const double scale = std::min(1.0, 224.0 / std::max(image.cols, image.rows));
    cv::Mat small;
    cv::resize(image, small, cv::Size(std::max(1, int(std::lround(image.cols * scale))),
                                      std::max(1, int(std::lround(image.rows * scale)))), 0, 0, cv::INTER_AREA);
    cv::Mat foreground, luma, dx, dy;
    if (small.cols >= 10 && small.rows >= 10) {
        try { cv::resize(ai::estimateForeground(small), foreground, small.size()); }
        catch (const cv::Exception&) {}
    }
    cv::cvtColor(small, luma, cv::COLOR_RGBA2GRAY);
    cv::Sobel(luma, dx, CV_32F, 1, 0, 1);
    cv::Sobel(luma, dy, CV_32F, 0, 1, 1);
    cv::Mat result(small.size(), CV_32F);
    for (int y = 0; y < small.rows; ++y) {
        const float plane = 0.90f - 0.65f * y / std::max(1, small.rows - 1);
        for (int x = 0; x < small.cols; ++x) {
            const float edge = std::min(1.0f, std::abs(dx.at<float>(y, x)) + std::abs(dy.at<float>(y, x)));
            const float fg = foreground.empty() ? 0.0f : foreground.at<float>(y, x);
            result.at<float>(y, x) = plane * (1 - 0.22f * edge) * (1 - 0.85f * fg) + 0.08f * fg;
        }
    }
    return result;
}

cv::Mat estimateDepth(const std::filesystem::path& model, bool installed, const cv::Mat& image, std::string& source) {
    if (installed) {
        for (bool directMl : {true, false}) {
            try {
                auto map = ai::predictImageMap(model, image, directMl, ai::ImageMapKind::InverseDepth);
                source = directMl ? "Depth Anything V2 (DirectML)" : "Depth Anything V2 (CPU)";
                return map;
            } catch (const std::exception&) {}
        }
    }
    source = "Offline";
    return offlineDepth(image);
}

} // namespace

bool RenderEngine::resolveDepth(ImageAsset& asset, const gpu::GpuTexture& geometry, const RenderOptions& options,
                                const EditParams& p, gpu::GpuTexture& result, std::string& error) {
    const auto painted = std::find_if(p.masks.begin(), p.masks.end(), [](const LocalMask& m) {
        return m.base.enabled && m.base.kind == MaskKind::Depth;
    });
    const bool manual = painted != p.masks.end();
    const bool embedded = asset.decoded.hasDisparity;
    if (!manual && !embedded && !p.bokehAutoDepth && !options.depthOverlay) return true;
    const int width = geometry.width, height = geometry.height;
    const auto model = userDataDir() / "Models" / "depth-anything-v2-small.onnx";
    std::error_code ec;
    const auto modified = std::filesystem::last_write_time(model, ec);
    const bool installed = !embedded && !ec;

    const int maxDim = std::max(asset.decoded.width, asset.decoded.height);
    const bool useHist = options.forHistogram && maxDim > kMaxHistEdge;
    const bool useDraft = (!options.forExport && !options.fullRes && !useHist && options.isInteractiveDraft && maxDim > kMaxDraftEdge);
    const bool useProxy = (!options.forExport && !options.fullRes && !useHist && !useDraft && maxDim > kMaxPreviewEdge);

    const std::string rawMatteKey = matteGeometryCacheKey(p, options) + (installed ? std::to_string(modified.time_since_epoch().count()) : "");
    const std::string refinedKey = geometryCacheKey(geometry, p, options) + (installed ? std::to_string(modified.time_since_epoch().count()) : "");

    gpu::GpuTexture manualMap;
    gpu::GpuTexture tempHistMap;
    const bool updateAssetCache = !manual && !options.forHistogram;
    auto& targetMap = manual ? manualMap : (options.forHistogram ? tempHistMap : asset.depth);

    try {
        if (!manual && !options.forHistogram && asset.depth.texture && asset.depthKey == refinedKey) {
            asset.depthSource = asset.automaticDepthSource;
            result = asset.depth;
            return true;
        }

        gpu::GpuTexture smallTemp;
        const gpu::GpuTexture* rawDepthTex = nullptr;
        if (manual) {
            const int mw = std::clamp(std::max(width, height), 32, 1024);
            auto rgba = rasterizeBrushMask(painted->base.strokes, mw);
            if (!gpu_.uploadRGBA32FToRGBA16F(mw, mw, rgba.data(), smallTemp)) {
                error = "Could not upload painted depth map";
                return false;
            }
            rawDepthTex = &smallTemp;
        } else if (embedded) {
            if (asset.depthRawKey != "embedded" || !asset.depthRaw.texture) {
                const int mw = asset.decoded.depthWidth, mh = asset.decoded.depthHeight;
                std::vector<float> rgba(asset.decoded.depth.size() * 4, 0.0f);
                for (size_t i = 0; i < asset.decoded.depth.size(); ++i) rgba[i * 4] = asset.decoded.depth[i];
                if (!gpu_.uploadRGBA32FToRGBA16F(mw, mh, rgba.data(), asset.depthRaw)) {
                    error = "Could not upload embedded depth map";
                    return false;
                }
                asset.depthRawKey = "embedded";
                asset.automaticDepthSource = "Embedded HEIF depth";
            }
            rawDepthTex = &asset.depthRaw;
        } else {
            // Resolution-independent ONNX raw depth cache: NEVER re-runs ONNX across draft/preview/histogram,
            // and never pollutes persistent raw depth cache with 384px histogram estimates!
            if (asset.depthRawKey == rawMatteKey && asset.depthRaw.texture) {
                rawDepthTex = &asset.depthRaw;
            } else {
                std::vector<float> pixels;
                if (!gpu_.downloadTextureToRGBA32F(geometry, pixels)) {
                    error = "Could not read the image for depth estimation";
                    return false;
                }
                cv::Mat input(height, width, CV_32FC4, pixels.data());
                std::string localDepthSrc;
                auto estimate = estimateDepth(model, installed, input, localDepthSrc);
                const int mw = estimate.cols, mh = estimate.rows;
                std::vector<float> rgba(estimate.total() * 4, 0.0f);
                for (int y = 0; y < mh; ++y)
                    for (int x = 0; x < mw; ++x)
                        rgba[(static_cast<size_t>(y) * mw + x) * 4] = estimate.at<float>(y, x);
                gpu::GpuTexture uploaded;
                if (!gpu_.uploadRGBA32FToRGBA16F(mw, mh, rgba.data(), uploaded)) {
                    error = "Could not upload estimated depth map";
                    return false;
                }
                if (options.forHistogram) {
                    smallTemp = std::move(uploaded);
                    rawDepthTex = &smallTemp;
                } else {
                    asset.automaticDepthSource = std::move(localDepthSrc);
                    asset.depthRaw = std::move(uploaded);
                    asset.depthRawKey = rawMatteKey;
                    rawDepthTex = &asset.depthRaw;
                }
            }
        }

        gpu::MaskShapeUniforms sample{};
        sample.kind = static_cast<int>(MaskKind::Brush);
        sample.inverted = manual && painted->base.inverted;

        // Safe base texture selection matching active resolution (fixes null-texture crash on draft HEIF!)
        const gpu::GpuTexture& base = useHist ? asset.gpuHistProxy
                                    : (useDraft ? asset.gpuDraftProxy
                                    : (useProxy ? asset.gpuProxy : asset.gpuSource));
        const std::vector<float>& linear = useHist ? asset.histLinear
                                         : (useDraft ? asset.draftLinear
                                         : (useProxy ? asset.proxyLinear : asset.decoded.rgbaLinear));
        const gpu::GpuTexture& guide = (embedded && !manual && base.texture) ? base : geometry;

        gpu::GpuTexture rawExpanded;
        if (!gpu_.borrowTexture2D(guide.width, guide.height, DXGI_FORMAT_R16G16B16A16_FLOAT, rawExpanded)) {
            error = "Could not allocate expanded depth texture";
            return false;
        }
        gpu::ScopedPooledTexture expandedGuard(gpu_, std::move(rawExpanded));
        if (!pipeline_->dispatchMaskShape(guide, expandedGuard.tex, sample, rawDepthTex)) {
            error = "Could not sample depth map";
            return false;
        }

        if (manual) {
            targetMap = expandedGuard.release();
        } else if (embedded) {
            if (!buildGeometryInput(asset, p, options, expandedGuard.tex, &linear, targetMap, error, true)) return false;
            if (updateAssetCache) {
                targetMap.pooled = false;
                asset.depthKey = refinedKey;
            }
        } else {
            gpu::GpuTexture refined;
            const float radius = std::max(4.0f, 9.0f * std::max(width, height) / 2200.0f);
            bool allocOk = options.forHistogram
                ? gpu_.borrowTexture2D(width, height, DXGI_FORMAT_R16G16B16A16_FLOAT, refined)
                : gpu_.createTexture2D(width, height, DXGI_FORMAT_R16G16B16A16_FLOAT, true, true, refined);
            if (!allocOk ||
                !pipeline_->dispatchRefineMask(geometry, expandedGuard.tex, refined, radius, 0.0022f)) {
                recycleIfPooled(refined);
                error = "Could not refine the depth map";
                return false;
            }
            targetMap = std::move(refined);
            if (updateAssetCache) {
                targetMap.pooled = false;
                asset.depthKey = refinedKey;
            }
        }

        asset.depthSource = manual ? "Painted depth" : asset.automaticDepthSource;
        result = std::move(targetMap);
        return true;
    } catch (const std::exception& ex) {
        error = ex.what();
        return false;
    }
}

bool RenderEngine::applyBokeh(ImageAsset& asset, const gpu::GpuTexture& geometry, const RenderOptions& options,
                              const EditParams& p, gpu::GpuTexture& image, std::string& error) {
    asset.depthSource.clear();
    if (p.bokehAmount <= 0 && !options.depthOverlay) return true;
    gpu::GpuTexture map;
    if (!resolveDepth(asset, geometry, options, p, map, error)) return false;
    if (!map.texture) return true;
    gpu::ScopedPooledTexture mapGuard;
    if (map.pooled) mapGuard = gpu::ScopedPooledTexture(gpu_, std::move(map));
    const gpu::GpuTexture& mapRef = mapGuard.tex.texture ? mapGuard.tex : map;

    const int width = image.width, height = image.height;
    gpu::GpuTexture result;
    if (!gpu_.borrowTexture2D(width, height, DXGI_FORMAT_R16G16B16A16_FLOAT, result)) {
        error = "Could not allocate the depth rendering surface";
        return false;
    }
    gpu::OpticalBokehUniforms u{};
    u.fullWidth = float(width); u.fullHeight = float(height);
    u.maxRadiusPx = float(0.03 * std::max(width, height) * std::clamp(p.bokehAmount / 100, 0., 1.));
    u.focusDepth = float(std::clamp(p.bokehFocusDepth, 0., 1.));
    u.focusRange = float(std::clamp(p.bokehFocusRange, 0.02, 0.6));
    u.highlightBoost = float(std::clamp(p.bokehHighlightBoost / 100, 0., 1.));
    u.catEye = float(std::clamp(p.bokehCatEye / 100, 0., 1.));
    u.blades = std::clamp(p.bokehBlades, 0, 16);
    bool rendered;
    if (options.depthOverlay) {
        gpu::DepthVisUniforms vis{};
        vis.focusDepth = u.focusDepth; vis.focusRange = u.focusRange;
        rendered = pipeline_->dispatchDepthVisualize(image, mapRef, result, vis);
    } else {
        rendered = pipeline_->dispatchOpticalBokeh(image, mapRef, result, u);
    }
    if (!rendered) {
        gpu_.recycleTexture2D(std::move(result));
        error = "Could not render optical depth of field";
        return false;
    }
    recycleIfPooled(image);
    image = std::move(result);
    return true;
}

bool RenderEngine::sampleDepth(ImageAsset& asset, const EditParams& p, const RenderOptions& options,
                               double x, double y, double& value) {
    if (!std::isfinite(x) || !std::isfinite(y)) return false;
    std::lock_guard lock(gpu_.gpuMutex());
    const bool proxy = !options.fullRes && std::max(asset.decoded.width, asset.decoded.height) > kMaxPreviewEdge;
    if (!uploadAssetIfNeeded(asset, proxy)) return false;
    const auto& source = proxy ? asset.gpuProxy : asset.gpuSource;
    const auto& linear = proxy ? asset.proxyLinear : asset.decoded.rgbaLinear;
    gpu::GpuTexture geometry, map;
    std::string error;
    if (!buildGeometryInput(asset, p, options, source, &linear, geometry, error)) return false;
    gpu::ScopedPooledTexture geomGuard;
    if (geometry.pooled) geomGuard = gpu::ScopedPooledTexture(gpu_, std::move(geometry));
    const gpu::GpuTexture& geomRef = geomGuard.tex.texture ? geomGuard.tex : geometry;
    if (!resolveDepth(asset, geomRef, options, p, map, error) || !map.texture) return false;
    gpu::ScopedPooledTexture mapGuard;
    if (map.pooled) mapGuard = gpu::ScopedPooledTexture(gpu_, std::move(map));
    const gpu::GpuTexture& mapRef = mapGuard.tex.texture ? mapGuard.tex : map;
    const int ix = std::min(mapRef.width - 1, int(std::clamp(x, 0.0, 1.0) * mapRef.width));
    const int iy = std::min(mapRef.height - 1, int(std::clamp(y, 0.0, 1.0) * mapRef.height));
    float depth;
    if (!gpu_.readHalfTextureRed(mapRef, ix, iy, depth) || !std::isfinite(depth)) return false;
    value = std::clamp(depth, 0.0f, 1.0f);
    return true;
}

} // namespace phos::core
