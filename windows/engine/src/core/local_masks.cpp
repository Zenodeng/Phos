#include "core/render_engine.h"
#include "core/brush_mask.h"
#include "ai/portrait_matte.h"
#include "ai/portrait_parts.h"
#include "ai/image_map.h"
#include <opencv2/imgproc.hpp>

#include <algorithm>
#include <cstdint>
#include <cstring>
#include <numbers>
#include <sstream>
#include <utility>

namespace phos::core {

namespace {

bool isSubjectMask(MaskKind kind) {
    return kind == MaskKind::Subject || kind == MaskKind::Foreground || kind == MaskKind::Background;
}

bool usesVisionMask(MaskKind kind) {
    return kind == MaskKind::Person || kind == MaskKind::Sky || isSubjectMask(kind) || ai::isPortraitPartKind(kind);
}

bool equalsIgnoreCaseAscii(const std::string& a, const std::string& b) {
    if (a.size() != b.size()) return false;
    for (size_t i = 0; i < a.size(); ++i) {
        char ca = a[i], cb = b[i];
        if (ca >= 'A' && ca <= 'Z') ca = static_cast<char>(ca - 'A' + 'a');
        if (cb >= 'A' && cb <= 'Z') cb = static_cast<char>(cb - 'A' + 'a');
        if (ca != cb) return false;
    }
    return true;
}

bool shapeDependsOnImageColor(const MaskShape& shape) {
    return shape.kind == MaskKind::ColorRange || shape.kind == MaskKind::LuminanceRange;
}

void hashMix(uint64_t& h, uint64_t v) {
    h ^= v + 0x9e3779b97f4a7c15ULL + (h << 6) + (h >> 2);
}

void hashFloat(uint64_t& h, float v) {
    uint32_t bits = 0;
    std::memcpy(&bits, &v, sizeof(bits));
    hashMix(h, bits);
}

uint64_t hashStrokes(const std::vector<BrushStroke>& strokes) {
    uint64_t h = 0xcbf29ce484222325ULL;
    hashMix(h, strokes.size());
    for (const auto& s : strokes) {
        hashFloat(h, s.radius);
        hashFloat(h, s.feather);
        hashMix(h, (s.erasing ? 1u : 0u) | (s.autoMask ? 2u : 0u) | (s.hasSampleRGB ? 4u : 0u));
        if (s.autoMask) {
            hashFloat(h, s.autoMaskTolerance);
            hashFloat(h, s.sampleRGB[0]);
            hashFloat(h, s.sampleRGB[1]);
            hashFloat(h, s.sampleRGB[2]);
        }
        hashMix(h, s.points.size());
        for (const auto& pt : s.points) {
            hashFloat(h, pt[0]);
            hashFloat(h, pt[1]);
        }
        hashMix(h, s.pressures.size());
        for (float pr : s.pressures) hashFloat(h, pr);
    }
    return h;
}

void hashShape(uint64_t& h, const MaskShape& s) {
    hashMix(h, static_cast<uint64_t>(s.kind));
    hashMix(h, (s.enabled ? 1u : 0u) | (s.inverted ? 2u : 0u) | (s.legacyRadial ? 4u : 0u));
    hashMix(h, static_cast<uint64_t>(s.operation));
    hashFloat(h, s.x0); hashFloat(h, s.y0); hashFloat(h, s.x1); hashFloat(h, s.y1);
    hashFloat(h, s.radiusX); hashFloat(h, s.radiusY); hashFloat(h, s.feather); hashFloat(h, s.angle);
    hashFloat(h, s.low); hashFloat(h, s.high); hashFloat(h, s.soft); hashFloat(h, s.tolerance);
    hashFloat(h, s.sample[0]); hashFloat(h, s.sample[1]); hashFloat(h, s.sample[2]);
    if (!s.strokes.empty()) hashMix(h, hashStrokes(s.strokes));
}

gpu::MaskShapeUniforms uniformsForShape(const MaskShape& shape) {
    gpu::MaskShapeUniforms u{};
    u.endpoints = {shape.x0, shape.y0, shape.x1, shape.y1};
    u.radial = {shape.radiusX, shape.radiusY, shape.feather, shape.angle * std::numbers::pi_v<float> / 180.0f};
    u.range = shape.kind == MaskKind::LuminanceRange
        ? gpu::Float4{shape.low, shape.high, shape.soft, 0.0f}
        : gpu::Float4{shape.sample[0], shape.sample[1], shape.sample[2], shape.tolerance};
    u.kind = static_cast<int32_t>(
        shape.kind == MaskKind::Depth ? MaskKind::Brush :
        shape.kind == MaskKind::Sky || isSubjectMask(shape.kind) || ai::isPortraitPartKind(shape.kind)
            ? MaskKind::Person : shape.kind);
    u.inverted = shape.inverted != (shape.kind == MaskKind::Background);
    u.legacyRadial = shape.legacyRadial;
    return u;
}

bool hasLocalAdjustments(const EditParams& p) {
    bool anyPointColor = std::any_of(p.pointColors.begin(), p.pointColors.end(), [](const PointColorSwatch& s) {
        return !s.isNeutral();
    });
    return std::abs(p.exposure) > 1e-4 || std::abs(p.contrast) > 0.01 || std::abs(p.saturation) > 1e-4 ||
        std::abs(p.temperature) > 1e-4 || std::abs(p.tint) > 1e-4 ||
        std::abs(p.highlights) > 0.01 || std::abs(p.shadows) > 0.01 ||
        std::abs(p.whites) > 0.01 || std::abs(p.blacks) > 0.01 ||
        std::abs(p.clarity) > 0.01 || std::abs(p.texture) > 0.01 || std::abs(p.dehaze) > 0.01 ||
        p.denoise > 0.01 || p.sharpen > 1e-4 || std::abs(p.localHueShift) > 0.01 ||
        !p.curve.isIdentity() || anyPointColor || (!p.clutName.empty() && p.clutStrength > 0.0001);
}

} // namespace

bool RenderEngine::applyLocalMasks(ImageAsset& asset, const gpu::GpuTexture& geometry, const RenderOptions& options,
                                   const EditParams& params, gpu::GpuTexture& image, std::string& error) {
    if (params.masks.empty() && !options.foregroundCutout) return true;

    const int w = image.width, h = image.height;
    const std::string resIndepKey = matteGeometryCacheKey(params, options);

    gpu::ScopedPooledTexture baseGuard, compGuard, combGuard;
    gpu::ScopedPooledTexture renderedGuard[2];
    int next = 0;

    auto ensurePooled = [&](gpu::ScopedPooledTexture& guard) -> bool {
        if (guard.tex.texture && guard.tex.width == w && guard.tex.height == h) return true;
        gpu::GpuTexture raw;
        if (!gpu_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, raw)) return false;
        guard = gpu::ScopedPooledTexture(gpu_, std::move(raw));
        return true;
    };

    const int side = std::clamp(std::max(w, h), 32, 1024);
    auto ensureAutoMaskGuide = [&]() -> const float* {
        if (asset.autoMaskGuideKey == resIndepKey && asset.autoMaskGuideSide == side &&
            asset.autoMaskGuideSrgb.size() == static_cast<size_t>(side) * side * 3ULL) {
            return asset.autoMaskGuideSrgb.data();
        }
        std::vector<float> geomPixels;
        if (!gpu_.downloadTextureToRGBA32F(geometry, geomPixels) || geometry.width <= 0 || geometry.height <= 0)
            return nullptr;
        cv::Mat src4(geometry.height, geometry.width, CV_32FC4, geomPixels.data());
        cv::Mat resized;
        if (geometry.width != side || geometry.height != side)
            cv::resize(src4, resized, cv::Size(side, side), 0, 0, cv::INTER_LINEAR);
        else
            resized = src4;
        std::vector<float> guide(static_cast<size_t>(side) * side * 3ULL);
        auto linToSrgb = [](float v) -> float {
            float c = std::clamp(v, 0.0f, 1.0f);
            return c <= 0.0031308f ? 12.92f * c : 1.055f * std::pow(c, 1.0f / 2.4f) - 0.055f;
        };
#pragma omp parallel for if(side >= 256) schedule(static)
        for (int y = 0; y < side; ++y) {
            const auto* row = resized.ptr<cv::Vec4f>(y);
            for (int x = 0; x < side; ++x) {
                size_t o = (static_cast<size_t>(y) * side + x) * 3ULL;
                guide[o + 0] = linToSrgb(row[x][0]);
                guide[o + 1] = linToSrgb(row[x][1]);
                guide[o + 2] = linToSrgb(row[x][2]);
            }
        }
        asset.autoMaskGuideKey = resIndepKey;
        asset.autoMaskGuideSide = side;
        asset.autoMaskGuideSrgb = std::move(guide);
        return asset.autoMaskGuideSrgb.data();
    };

    auto getBrushTexture = [&](const std::vector<BrushStroke>& strokes, gpu::GpuTexture& tempOut) -> const gpu::GpuTexture* {
        bool needsGuide = false;
        for (const auto& st : strokes) {
            if (!st.erasing && st.autoMask && st.hasSampleRGB) { needsGuide = true; break; }
        }
        std::ostringstream bk;
        bk << side << '|' << hashStrokes(strokes);
        if (needsGuide) bk << '|' << resIndepKey;
        const std::string key = bk.str();
        if (auto it = asset.brushTextureCache.find(key); it != asset.brushTextureCache.end() && it->second.texture) {
            return &it->second;
        }
        const float* guidePtr = needsGuide ? ensureAutoMaskGuide() : nullptr;
        auto rgba = rasterizeBrushMask(strokes, side, guidePtr);
        gpu::GpuTexture uploaded;
        if (!gpu_.uploadRGBA32FToRGBA16F(side, side, rgba.data(), uploaded)) return nullptr;
        if (options.forHistogram) {
            tempOut = std::move(uploaded);
            return &tempOut;
        }
        if (asset.brushTextureCache.size() >= 16) asset.brushTextureCache.clear();
        auto& stored = asset.brushTextureCache[key];
        stored = std::move(uploaded);
        return &stored;
    };

    // Resolution-independent ONNX portrait matte cache (never re-runs ONNX on draft <-> proxy switch, and never polluted by 384px histogram!)
    auto getPortrait = [&](gpu::GpuTexture& tempOut) -> const gpu::GpuTexture* {
        if (asset.portraitKey == resIndepKey && asset.portrait.texture) {
            return &asset.portrait;
        }
        std::vector<float> pixels, matte;
        int mw = 0, mh = 0;
        gpu::GpuTexture uploaded;
        if (gpu_.downloadTextureToRGBA32F(geometry, pixels) &&
            ai::portraitMatte(assetsDir_ / "Models" / "modnet-portrait.onnx", geometry.width, geometry.height,
                              pixels.data(), mw, mh, matte)) {
            gpu_.uploadRGBA32FToRGBA16F(mw, mh, matte.data(), uploaded);
        }
        if (options.forHistogram) {
            tempOut = std::move(uploaded);
            return tempOut.texture ? &tempOut : nullptr;
        }
        asset.portraitKey = resIndepKey;
        asset.portrait = std::move(uploaded);
        return asset.portrait.texture ? &asset.portrait : nullptr;
    };

    // Resolution-independent ONNX sky/subject matte cache
    auto getSemantic = [&](bool sky, gpu::GpuTexture& tempOut) -> const gpu::GpuTexture* {
        const auto model = sky ? userDataDir() / "Models" / "skyseg.onnx" : assetsDir_ / "Models" / "u2netp.onnx";
        std::error_code status;
        const auto modified = std::filesystem::last_write_time(model, status);
        std::string key = resIndepKey;
        if (!status) key += "|" + std::to_string(modified.time_since_epoch().count());
        auto& cachedKey = sky ? asset.skyKey : asset.subjectKey;
        auto& cached = sky ? asset.sky : asset.subject;
        if (cachedKey == key && cached.texture) return &cached;
        std::vector<float> pixels;
        if (!gpu_.downloadTextureToRGBA32F(geometry, pixels)) return nullptr;
        cv::Mat source(geometry.height, geometry.width, CV_32FC4, pixels.data()), result;
        try {
            if (sky) result = ai::skyMask(model, source);
            else {
                if (!status) {
                    for (bool directMl : {true, false}) {
                        try { result = ai::predictImageMap(model, source, directMl, ai::ImageMapKind::Subject); break; }
                        catch (const std::exception&) {}
                    }
                }
                if (result.empty()) result = ai::estimateForeground(source);
            }
        } catch (const std::exception&) {
            return nullptr;
        }
        std::vector<float> rgba(result.total() * 4, 0.0f);
        for (int y = 0; y < result.rows; ++y) {
            const auto* row = result.ptr<float>(y);
            for (int x = 0; x < result.cols; ++x)
                rgba[(static_cast<size_t>(y) * result.cols + x) * 4] = row[x];
        }
        gpu::GpuTexture matte;
        if (!gpu_.uploadRGBA32FToRGBA16F(result.cols, result.rows, rgba.data(), matte)) return nullptr;
        if (options.forHistogram) {
            tempOut = std::move(matte);
            return &tempOut;
        }
        cachedKey = std::move(key);
        cached = std::move(matte);
        return &cached;
    };

    // Resolution-independent ONNX portrait-part matte cache
    auto getPortraitPart = [&](MaskKind kind, gpu::GpuTexture& tempOut) -> const gpu::GpuTexture* {
        const int idx = static_cast<int>(kind) - static_cast<int>(MaskKind::FaceSkin);
        if (idx < 0 || idx >= static_cast<int>(asset.portraitParts.size())) return nullptr;
        const auto partModel = userDataDir() / "Models" / "face_parsing.onnx";
        std::error_code status;
        const auto modified = std::filesystem::last_write_time(partModel, status);
        std::string key = resIndepKey;
        if (!status) key += "|" + std::to_string(modified.time_since_epoch().count());

        auto& entry = asset.portraitParts[static_cast<size_t>(idx)];
        if (entry.key == key && entry.texture.texture) return &entry.texture;
        std::vector<float> pixels;
        if (!gpu_.downloadTextureToRGBA32F(geometry, pixels)) return nullptr;
        cv::Mat source(geometry.height, geometry.width, CV_32FC4, pixels.data());

        cv::Mat personMatte(geometry.height, geometry.width, CV_32FC1, cv::Scalar(1.0f));
        gpu::GpuTexture tempPortrait;
        if (const auto* portraitTex = getPortrait(tempPortrait)) {
            std::vector<float> pPixels;
            if (gpu_.downloadTextureToRGBA32F(*portraitTex, pPixels) &&
                pPixels.size() >= static_cast<size_t>(portraitTex->width) * portraitTex->height * 4) {
                cv::Mat pm(portraitTex->height, portraitTex->width, CV_32FC1);
                for (int y = 0; y < portraitTex->height; ++y) {
                    auto* row = pm.ptr<float>(y);
                    for (int x = 0; x < portraitTex->width; ++x)
                        row[x] = pPixels[(static_cast<size_t>(y) * portraitTex->width + x) * 4];
                }
                if (pm.cols != geometry.width || pm.rows != geometry.height) {
                    cv::resize(pm, personMatte, cv::Size(geometry.width, geometry.height), 0, 0, cv::INTER_LINEAR);
                } else {
                    personMatte = pm;
                }
            }
        }

        cv::Mat result = ai::portraitPartMask(kind, source, personMatte, partModel);
        if (result.empty()) return nullptr;
        std::vector<float> rgba(result.total() * 4, 0.0f);
        for (int y = 0; y < result.rows; ++y) {
            const auto* row = result.ptr<float>(y);
            for (int x = 0; x < result.cols; ++x)
                rgba[(static_cast<size_t>(y) * result.cols + x) * 4] = row[x];
        }
        gpu::GpuTexture matte;
        if (!gpu_.uploadRGBA32FToRGBA16F(result.cols, result.rows, rgba.data(), matte)) return nullptr;
        if (options.forHistogram) {
            tempOut = std::move(matte);
            return &tempOut;
        }
        entry.key = std::move(key);
        entry.texture = std::move(matte);
        return &entry.texture;
    };

    auto renderShape = [&](const MaskShape& shape, gpu::GpuTexture& dest) {
        gpu::GpuTexture tempBrush;
        const gpu::GpuTexture* matte = nullptr;
        if (shape.kind == MaskKind::Brush || shape.kind == MaskKind::Depth) {
            matte = getBrushTexture(shape.strokes, tempBrush);
            if (!matte) return false;
        } else if (ai::isPortraitPartKind(shape.kind)) {
            matte = getPortraitPart(shape.kind, tempBrush);
            if (!matte) {
                const float zero[4]{};
                if (!gpu_.uploadRGBA32FToRGBA16F(1, 1, zero, tempBrush)) return false;
                matte = &tempBrush;
                auto u = uniformsForShape(shape);
                u.inverted = 0;
                return pipeline_->dispatchMaskShape(image, dest, u, matte);
            }
        } else if (shape.kind == MaskKind::Person || shape.kind == MaskKind::Sky || isSubjectMask(shape.kind)) {
            matte = shape.kind == MaskKind::Person ? getPortrait(tempBrush) : getSemantic(shape.kind == MaskKind::Sky, tempBrush);
            if (!matte) {
                const float zero[4]{};
                if (!gpu_.uploadRGBA32FToRGBA16F(1, 1, zero, tempBrush)) return false;
                matte = &tempBrush;
                auto u = uniformsForShape(shape);
                u.inverted = 0;
                if (options.foregroundCutout && shape.kind == MaskKind::Foreground) return false;
                return pipeline_->dispatchMaskShape(image, dest, u, matte);
            }
        }
        return pipeline_->dispatchMaskShape(image, dest, uniformsForShape(shape), matte);
    };

    gpu::GpuTexture cutoutMask;
    gpu::ScopedPooledTexture cutoutMaskGuard;
    gpu::GpuTexture overlayMaskTex;
    gpu::ScopedPooledTexture overlayMaskGuard;
    gpu::ScopedPooledTexture incomingImageGuard;
    if (image.pooled) {
        incomingImageGuard = gpu::ScopedPooledTexture(gpu_, std::move(image));
        image = incomingImageGuard.tex;
        image.pooled = false;
    }
    const bool wantOverlay = !options.forExport && !options.forHistogram && !options.maskOverlayId.empty();
    const float refScale = std::max(0.15f, static_cast<float>(std::max(w, h)) / 2200.0f);
    bool colorStateMutatedByPriorMask = false;

    for (const auto& mask : params.masks) {
        if (mask.base.kind == MaskKind::Unsupported) continue;
        const bool isOverlayTarget = wantOverlay && !mask.id.empty() && equalsIgnoreCaseAscii(mask.id, options.maskOverlayId);
        if (!mask.base.enabled && !isOverlayTarget) continue;
        const bool isDepth = mask.base.kind == MaskKind::Depth;
        const bool cutout = mask.base.enabled && !isDepth && options.foregroundCutout && mask.base.kind == MaskKind::Foreground && !cutoutMask.texture;
        const bool adjust = mask.base.enabled && !isDepth && hasLocalAdjustments(mask.adjustment);
        if (!cutout && !adjust && !isOverlayTarget) continue;

        bool dependsOnColor = shapeDependsOnImageColor(mask.base);
        bool hasAI = usesVisionMask(mask.base.kind);
        for (const auto& c : mask.components) {
            if (!c.enabled) continue;
            if (shapeDependsOnImageColor(c)) dependsOnColor = true;
            if (usesVisionMask(c.kind)) hasAI = true;
        }
        const bool applyGuidedRefine = mask.refineEdges && hasAI;
        const bool canCacheMatte = !options.forHistogram && !options.forExport && (!dependsOnColor || !colorStateMutatedByPriorMask);

        std::string compiledKey;
        const gpu::GpuTexture* finalMatte = nullptr;
        if (canCacheMatte) {
            uint64_t mh = 0xcbf29ce484222325ULL;
            hashShape(mh, mask.base);
            hashMix(mh, applyGuidedRefine ? 1u : 0u);
            hashMix(mh, mask.components.size());
            for (const auto& c : mask.components) {
                if (c.enabled) hashShape(mh, c);
            }
            if (!mask.refinements.empty()) hashMix(mh, hashStrokes(mask.refinements));
            std::ostringstream ck;
            ck << w << 'x' << h << '|' << resIndepKey << '|' << mh;
            if (dependsOnColor) ck << '|' << asset.globalStageKey;
            compiledKey = ck.str();

            if (auto it = asset.compiledMaskMatteCache.find(compiledKey);
                it != asset.compiledMaskMatteCache.end() && it->second.texture) {
                finalMatte = &it->second;
            }
        }

        if (!finalMatte) {
            if (!ensurePooled(baseGuard) || !renderShape(mask.base, baseGuard.tex)) {
                error = "Could not render the local mask";
                return false;
            }

            if (!isDepth) {
                for (const auto& shape : mask.components) {
                    if (!shape.enabled || shape.kind == MaskKind::Unsupported || shape.kind == MaskKind::Depth) continue;
                    gpu::BoolMaskUniforms boolean{};
                    boolean.mode = shape.operation;
                    if (!ensurePooled(compGuard) || !ensurePooled(combGuard) ||
                        !renderShape(shape, compGuard.tex) ||
                        !pipeline_->dispatchBoolMask(baseGuard.tex, compGuard.tex, combGuard.tex, boolean)) {
                        error = "Could not combine the local mask";
                        return false;
                    }
                    std::swap(baseGuard, combGuard);
                }
            }

            if (!mask.refinements.empty()) {
                gpu::GpuTexture tempPaint;
                const gpu::GpuTexture* paintTex = getBrushTexture(mask.refinements, tempPaint);
                if (!paintTex || !ensurePooled(combGuard) ||
                    !pipeline_->dispatchMaskPaint(baseGuard.tex, *paintTex, combGuard.tex)) {
                    error = "Could not render mask refinements";
                    return false;
                }
                std::swap(baseGuard, combGuard);
            }

            if (applyGuidedRefine) {
                if (!ensurePooled(combGuard) ||
                    !pipeline_->dispatchRefineMask(geometry, baseGuard.tex, combGuard.tex,
                                                   std::max(3.0f, 7.0f * refScale), 0.0018f)) {
                    error = "Could not refine the AI local mask";
                    return false;
                }
                std::swap(baseGuard, combGuard);
            }

            if (canCacheMatte) {
                if (asset.compiledMaskMatteCache.size() >= 12) asset.compiledMaskMatteCache.clear();
                auto& cached = asset.compiledMaskMatteCache[compiledKey];
                cached = baseGuard.release();
                cached.pooled = false;
                finalMatte = &cached;
            } else {
                finalMatte = &baseGuard.tex;
            }
        }

        if (isOverlayTarget && finalMatte && finalMatte->texture) {
            if (!canCacheMatte && baseGuard.tex.texture.Get() == finalMatte->texture.Get()) {
                overlayMaskGuard = gpu::ScopedPooledTexture(gpu_, baseGuard.release());
                overlayMaskTex = overlayMaskGuard.tex;
                finalMatte = &overlayMaskGuard.tex;
            } else {
                overlayMaskTex = *finalMatte;
            }
        }
        if (cutout && finalMatte && finalMatte->texture) {
            if (!canCacheMatte && baseGuard.tex.texture.Get() == finalMatte->texture.Get()) {
                cutoutMaskGuard = gpu::ScopedPooledTexture(gpu_, baseGuard.release());
                cutoutMask = cutoutMaskGuard.tex;
                finalMatte = &cutoutMaskGuard.tex;
            } else {
                cutoutMask = *finalMatte;
            }
        }
        if (!adjust) continue;

        EditParams localAdj = mask.adjustment;
        localAdj.clutHighlightProtect = params.clutHighlightProtect;
        gpu::GpuTexture adjusted;
        if (!renderColorStages(image, localAdj, false, adjusted, error)) return false;
        if (!adjusted.texture || adjusted.texture.Get() == image.texture.Get()) continue;
        gpu::ScopedPooledTexture adjustedGuard;
        if (adjusted.pooled) adjustedGuard = gpu::ScopedPooledTexture(gpu_, std::move(adjusted));
        const gpu::GpuTexture& adjRef = adjustedGuard.tex.texture ? adjustedGuard.tex : adjusted;
        if (!ensurePooled(renderedGuard[next])) {
            error = "Could not allocate local mask output texture";
            return false;
        }
        if (!pipeline_->dispatchLocalMaskBlend(image, adjRef, cutout ? cutoutMask : *finalMatte, renderedGuard[next].tex)) {
            error = "Could not blend the local adjustment";
            return false;
        }
        image = renderedGuard[next].tex;
        colorStateMutatedByPriorMask = true;
        next ^= 1;
    }

    if (wantOverlay && overlayMaskTex.texture) {
        if (!ensurePooled(renderedGuard[next])) {
            error = "Could not allocate mask overlay output texture";
            return false;
        }
        if (!pipeline_->dispatchMaskRedOverlay(image, overlayMaskTex, renderedGuard[next].tex)) {
            error = "Could not render mask red overlay";
            return false;
        }
        image = renderedGuard[next].tex;
    }

    // If image points into one of the active guards, release ownership so destructor does not recycle it while returned!
    if (image.texture) {
        if (incomingImageGuard.tex.texture.Get() == image.texture.Get()) image = incomingImageGuard.release();
        else if (renderedGuard[0].tex.texture.Get() == image.texture.Get()) image = renderedGuard[0].release();
        else if (renderedGuard[1].tex.texture.Get() == image.texture.Get()) image = renderedGuard[1].release();
    }

    if (options.foregroundCutout) {
        if (!cutoutMask.texture) {
            error = "Foreground cutout requires an enabled foreground mask";
            return false;
        }
        gpu::GpuTexture output;
        if (!gpu_.borrowTexture2D(w, h, DXGI_FORMAT_R16G16B16A16_FLOAT, output) ||
            !pipeline_->dispatchMaskPaint(image, cutoutMask, output, true)) {
            if (output.texture) gpu_.recycleTexture2D(std::move(output));
            error = "Could not apply the foreground alpha mask";
            return false;
        }
        recycleIfPooled(image);
        image = std::move(output);
    }
    return true;
}

} // namespace phos::core
