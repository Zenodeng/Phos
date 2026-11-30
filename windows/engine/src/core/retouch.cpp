#include "core/render_engine.h"
#include "core/brush_mask.h"
#include "ai/inpainting.h"

#include <algorithm>
#include <cstring>
#include <opencv2/imgproc.hpp>
#if __has_include(<opencv2/geometry.hpp>)
#include <opencv2/geometry.hpp>
#endif
#include <opencv2/photo.hpp>

namespace phos::core {

namespace {

void applySpot(cv::Mat& image, const RetouchRegion& spot, const std::filesystem::path& model,
               bool available, std::string& source) {
    if (!spot.enabled || spot.shape.points.empty() || spot.opacity <= 0) return;
    const int side = std::clamp(std::max(image.cols, image.rows), 32, 1024);
    auto paint = rasterizeBrushMask({spot.shape}, side);
    cv::Mat packed(side, side, CV_32FC4, paint.data());
    cv::Mat weight;
    cv::extractChannel(packed, weight, 0);

    cv::Mat occupied = weight > 0.015f;
    cv::Rect bounds = cv::boundingRect(occupied);
    if (bounds.empty()) return;
    const double scaleX = static_cast<double>(image.cols) / side;
    const double scaleY = static_cast<double>(image.rows) / side;
    const bool neural = spot.mode == RetouchKind::Remove && available;
    const int context = neural ? std::max(32, int(std::ceil(std::max(bounds.width * scaleX, bounds.height * scaleY) * 0.5))) : 6;
    const int x0 = std::max(0, static_cast<int>(std::floor(bounds.x * scaleX)) - context);
    const int y0 = std::max(0, static_cast<int>(std::floor(bounds.y * scaleY)) - context);
    const int x1 = std::min(image.cols, static_cast<int>(std::ceil((bounds.x + bounds.width) * scaleX)) + context);
    const int y1 = std::min(image.rows, static_cast<int>(std::ceil((bounds.y + bounds.height) * scaleY)) + context);
    const cv::Rect roi(x0, y0, x1 - x0, y1 - y0);
    if (roi.width < 2 || roi.height < 2) return;

    cv::Mat alpha;
    cv::Matx23d destinationToWeight(
        1.0 / scaleX, 0.0, (roi.x + 0.5) / scaleX - 0.5,
        0.0, 1.0 / scaleY, (roi.y + 0.5) / scaleY - 0.5);
    cv::warpAffine(weight, alpha, destinationToWeight, roi.size(), cv::INTER_LINEAR | cv::WARP_INVERSE_MAP);

    cv::Mat area = image(roi);
    cv::Mat replacement;
    if (spot.mode == RetouchKind::Clone || (spot.mode == RetouchKind::Heal && spot.hasSource)) {
        const auto& first = spot.shape.points.front();
        const int offsetX = spot.hasSource ? static_cast<int>(std::lround((spot.sourceX - first[0]) * image.cols))
                                           : (roi.x + roi.width * 2 < image.cols ? roi.width : -roi.width);
        const int offsetY = spot.hasSource ? static_cast<int>(std::lround((first[1] - spot.sourceY) * image.rows)) : 0;
        const int sx = std::clamp(roi.x + offsetX, 0, image.cols - roi.width);
        const int sy = std::clamp(roi.y + offsetY, 0, image.rows - roi.height);
        replacement = image(cv::Rect(sx, sy, roi.width, roi.height)).clone();
        if (spot.mode == RetouchKind::Heal) {
            cv::Mat border = alpha < 0.015f;
            if (cv::countNonZero(border) > 0) {
                const cv::Scalar shift = cv::mean(area, border) - cv::mean(replacement, border);
                cv::add(replacement, shift, replacement);
            }
        }
    } else {
        cv::Mat hard = alpha > 0.025f;
        const int maskedPixels = cv::countNonZero(hard);
        if (maskedPixels == hard.rows * hard.cols || maskedPixels == 0) return;
        std::string backend;
        if (!neural || !ai::inpaintLaMa(model, area, hard, replacement, backend)) {
            replacement = area.clone();
            for (int channel = 0; channel < 3; ++channel) {
                cv::Mat input, filled;
                cv::extractChannel(area, input, channel);
                const int method = spot.mode == RetouchKind::Remove ? cv::INPAINT_TELEA : cv::INPAINT_NS;
                cv::inpaint(input, hard, filled, 3.0, method);
                cv::insertChannel(filled, replacement, channel);
            }
            if (spot.mode == RetouchKind::Remove) backend = "Offline removal";
        }
        if (!backend.empty()) {
            if (source.empty()) source = std::move(backend);
            else if (source != backend) source = "Mixed inpainting backends";
        }
    }

    const float opacity = std::clamp(spot.opacity, 0.0f, 1.0f);
    for (int y = 0; y < roi.height; ++y) {
        auto* dst = area.ptr<cv::Vec4f>(y);
        const auto* src = replacement.ptr<cv::Vec4f>(y);
        const auto* a = alpha.ptr<float>(y);
        for (int x = 0; x < roi.width; ++x) {
            for (int c = 0; c < 3; ++c) {
                if (std::isfinite(src[x][c]))
                    dst[x][c] = std::max(0.0f, std::lerp(dst[x][c], src[x][c], opacity * a[x]));
            }
        }
    }
}

} // namespace

static uint64_t hashRetouchList(const std::vector<RetouchRegion>& list) {
    uint64_t h = 0xcbf29ce484222325ULL;
    auto mix = [&](uint64_t v) { h ^= v + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2); };
    auto mixF = [&](float f) { uint32_t b = 0; std::memcpy(&b, &f, sizeof(b)); mix(b); };
    mix(list.size());
    for (const auto& r : list) {
        mix(static_cast<uint64_t>(r.mode));
        mix((r.enabled ? 1u : 0u) | (r.hasSource ? 2u : 0u));
        mixF(r.opacity);
        mixF(r.sourceX);
        mixF(r.sourceY);
        mixF(r.shape.radius);
        mixF(r.shape.feather);
        mix(r.shape.points.size());
        for (const auto& pt : r.shape.points) {
            mixF(pt[0]);
            mixF(pt[1]);
        }
    }
    return h;
}

bool RenderEngine::applyRetouch(ImageAsset& asset, const EditParams& params, const RenderOptions& options,
                                gpu::GpuTexture& image, std::string& error) {
    asset.retouchSource.clear();
    const bool hasEdits = std::any_of(params.retouch.begin(), params.retouch.end(), [](const auto& spot) {
        return spot.enabled && spot.opacity > 0 && !spot.shape.points.empty();
    });
    if (!hasEdits) {
        if (!options.forHistogram && !asset.retouchKey.empty()) {
            asset.retouchKey.clear();
            asset.retouched = {};
            asset.retouchEdits.clear();
            asset.cachedRetouchSource.clear();
        }
        return true;
    }

    const auto model = userDataDir() / "Models" / "lama_fp32.onnx";
    std::error_code status;
    const auto modified = std::filesystem::last_write_time(model, status);
    const bool available = !status;
    auto key = geometryCacheKey(image, params, options) + (options.forExport || options.fullRes ? "|full" : "|preview") +
               "|rh=" + std::to_string(hashRetouchList(params.retouch));
    if (available) key += "|" + std::to_string(modified.time_since_epoch().count());
    if (!options.forHistogram && asset.retouched.texture && asset.retouchKey == key && asset.retouchEdits == params.retouch) {
        image = asset.retouched;
        asset.retouchSource = asset.cachedRetouchSource;
        return true;
    }

    std::vector<float> pixels;
    if (!gpu_.downloadTextureToRGBA32F(image, pixels)) {
        error = "Could not read back the image for retouching";
        return false;
    }
    std::string localSource;
    try {
        cv::Mat edited(image.height, image.width, CV_32FC4, pixels.data());
        for (const auto& spot : params.retouch)
            applySpot(edited, spot, model, available, localSource);
    } catch (const cv::Exception& exception) {
        error = exception.what();
        return false;
    }
    gpu::GpuTexture texture;
    if (!gpu_.uploadRGBA32FToRGBA16F(image.width, image.height, pixels.data(), texture)) {
        error = "Could not upload the retouched image";
        return false;
    }
    if (!options.forHistogram) {
        asset.retouched = texture;
        asset.retouchKey = std::move(key);
        asset.retouchEdits = params.retouch;
        asset.retouchSource = localSource;
        asset.cachedRetouchSource = std::move(localSource);
    }
    image = std::move(texture);
    return true;
}

} // namespace phos::core
