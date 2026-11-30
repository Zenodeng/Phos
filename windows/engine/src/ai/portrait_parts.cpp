#include "ai/portrait_parts.h"
#include "ai/image_map.h"
#include "ai/onnx_runtime.h"
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <array>
#include <cmath>
#include <vector>

namespace phos::ai {

bool isPortraitPartKind(core::MaskKind kind) {
    using K = core::MaskKind;
    return kind == K::FaceSkin || kind == K::BodySkin || kind == K::Eyes || kind == K::Eyebrows ||
           kind == K::Lips || kind == K::Teeth || kind == K::Hair || kind == K::Clothes;
}

namespace {

// BiSeNet CelebAMask-HQ / 19-class parsing label IDs:
// 0:bg, 1:skin, 2:l_brow, 3:r_brow, 4:l_eye, 5:r_eye, 6:eye_g, 7:l_ear, 8:r_ear,
// 9:ear_r, 10:nose, 11:mouth, 12:u_lip, 13:l_lip, 14:neck, 15:neck_l, 16:cloth, 17:hair, 18:hat
cv::Mat runBisenetOnnx(const std::filesystem::path& model, const cv::Mat& source, core::MaskKind kind) {
    for (bool dml : {true, false}) {
        try {
            auto cached = acquireOnnxSession(model, dml);
            auto& session = *cached;
            if (session.GetInputCount() < 1 || session.GetOutputCount() < 1) continue;
            auto info = session.GetInputTypeInfo(0).GetTensorTypeAndShapeInfo();
            auto dims = info.GetShape();
            if (info.GetElementType() != ONNX_TENSOR_ELEMENT_DATA_TYPE_FLOAT || dims.size() != 4) continue;
            int rows = (dims[2] > 0 && dims[2] <= 1024) ? static_cast<int>(dims[2]) : 512;
            int cols = (dims[3] > 0 && dims[3] <= 1024) ? static_cast<int>(dims[3]) : 512;

            cv::Mat resized;
            cv::resize(source, resized, cv::Size(cols, rows), 0, 0, cv::INTER_AREA);
            const size_t plane = static_cast<size_t>(rows) * cols;
            std::vector<float> input(plane * 3);
            constexpr float mean[]{0.485f, 0.456f, 0.406f}, stdv[]{0.229f, 0.224f, 0.225f};
            for (int y = 0; y < rows; ++y) {
                const auto* px = resized.ptr<cv::Vec4f>(y);
                for (int x = 0; x < cols; ++x) {
                    for (int c = 0; c < 3; ++c) {
                        input[c * plane + static_cast<size_t>(y) * cols + x] = (toSrgb(px[x][c]) - mean[c]) / stdv[c];
                    }
                }
            }

            Ort::AllocatorWithDefaultOptions allocator;
            auto inName = session.GetInputNameAllocated(0, allocator);
            auto outName = session.GetOutputNameAllocated(0, allocator);
            const char* names[]{inName.get()};
            const char* outs[]{outName.get()};
            const std::array<int64_t, 4> shape{1, 3, rows, cols};
            auto mem = Ort::MemoryInfo::CreateCpu(OrtArenaAllocator, OrtMemTypeDefault);
            auto tensor = Ort::Value::CreateTensor<float>(mem, input.data(), input.size(), shape.data(), shape.size());
            auto res = session.Run(Ort::RunOptions{nullptr}, names, &tensor, 1, outs, 1);
            auto outInfo = res[0].GetTensorTypeAndShapeInfo();
            auto od = outInfo.GetShape();
            if (od.size() != 4 || od[1] < 18 || od[2] <= 0 || od[3] <= 0) continue;

            const int classes = static_cast<int>(od[1]), oh = static_cast<int>(od[2]), ow = static_cast<int>(od[3]);
            const float* logits = res[0].GetTensorData<float>();
            const size_t clsPlane = static_cast<size_t>(oh) * ow;
            cv::Mat matte(oh, ow, CV_32FC1, cv::Scalar(0.0f));
            for (int y = 0; y < oh; ++y) {
                auto* dst = matte.ptr<float>(y);
                for (int x = 0; x < ow; ++x) {
                    size_t off = static_cast<size_t>(y) * ow + x;
                    int best = 0;
                    float bestV = logits[off];
                    for (int c = 1; c < classes; ++c) {
                        float v = logits[static_cast<size_t>(c) * clsPlane + off];
                        if (v > bestV) { bestV = v; best = c; }
                    }
                    using K = core::MaskKind;
                    bool match = false;
                    switch (kind) {
                        case K::FaceSkin: match = (best == 1 || best == 7 || best == 8 || best == 10); break;
                        case K::BodySkin: match = (best == 14); break;
                        case K::Eyes: match = (best == 4 || best == 5); break;
                        case K::Eyebrows: match = (best == 2 || best == 3); break;
                        case K::Lips: match = (best == 12 || best == 13); break;
                        case K::Teeth: match = (best == 11); break;
                        case K::Hair: match = (best == 17); break;
                        case K::Clothes: match = (best == 16); break;
                        default: break;
                    }
                    dst[x] = match ? 1.0f : 0.0f;
                }
            }
            return matte;
        } catch (const std::exception&) {}
    }
    return {};
}

cv::Mat buildSrgbU8(const cv::Mat& sourceRgba32f, int w, int h) {
    cv::Mat small, bgr(h, w, CV_8UC3);
    cv::resize(sourceRgba32f, small, cv::Size(w, h), 0, 0, cv::INTER_AREA);
    for (int y = 0; y < h; ++y) {
        const auto* row = small.ptr<cv::Vec4f>(y);
        auto* dst = bgr.ptr<cv::Vec3b>(y);
        for (int x = 0; x < w; ++x) {
            dst[x][2] = cv::saturate_cast<uint8_t>(255.0f * toSrgb(row[x][0]));
            dst[x][1] = cv::saturate_cast<uint8_t>(255.0f * toSrgb(row[x][1]));
            dst[x][0] = cv::saturate_cast<uint8_t>(255.0f * toSrgb(row[x][2]));
        }
    }
    return bgr;
}

} // namespace

cv::Mat portraitPartMask(core::MaskKind kind, const cv::Mat& sourceRgba32f, const cv::Mat& personMatte,
                         const std::filesystem::path& optionalModelPath) {
    if (!isPortraitPartKind(kind) || sourceRgba32f.empty()) return {};

    if (!optionalModelPath.empty()) {
        std::error_code ec;
        if (std::filesystem::is_regular_file(optionalModelPath, ec)) {
            cv::Mat onnxMatte = runBisenetOnnx(optionalModelPath, sourceRgba32f, kind);
            if (!onnxMatte.empty()) return onnxMatte;
        }
    }

    // Classical photometric + personMatte anthropometric fallback (works 100% offline/zero-model)
    const double scale = std::min(1.0, 256.0 / std::max(sourceRgba32f.cols, sourceRgba32f.rows));
    const int w = std::max(16, static_cast<int>(std::lround(sourceRgba32f.cols * scale)));
    const int h = std::max(16, static_cast<int>(std::lround(sourceRgba32f.rows * scale)));

    cv::Mat bgr = buildSrgbU8(sourceRgba32f, w, h);
    cv::Mat ycrcb, hsv;
    cv::cvtColor(bgr, ycrcb, cv::COLOR_BGR2YCrCb);
    cv::cvtColor(bgr, hsv, cv::COLOR_BGR2HSV);

    cv::Mat matteSmall;
    if (!personMatte.empty()) {
        cv::resize(personMatte, matteSmall, cv::Size(w, h), 0, 0, cv::INTER_LINEAR);
    } else {
        matteSmall = cv::Mat(h, w, CV_32FC1, cv::Scalar(1.0f));
    }

    // Find person bounding box from matte > 0.35
    int minX = w, maxX = -1, minY = h, maxY = -1;
    cv::Mat skin(h, w, CV_32FC1, cv::Scalar(0.0f));
    for (int y = 0; y < h; ++y) {
        const auto* ycc = ycrcb.ptr<cv::Vec3b>(y);
        const auto* hs = hsv.ptr<cv::Vec3b>(y);
        const auto* pm = matteSmall.ptr<float>(y);
        auto* sk = skin.ptr<float>(y);
        for (int x = 0; x < w; ++x) {
            float m = std::clamp(pm[x], 0.0f, 1.0f);
            if (m > 0.35f) {
                minX = std::min(minX, x); maxX = std::max(maxX, x);
                minY = std::min(minY, y); maxY = std::max(maxY, y);
            }
            int cr = ycc[x][1], cb = ycc[x][2];
            int hue = hs[x][0], sat = hs[x][1], val = hs[x][2];
            bool isSkin = (cr >= 133 && cr <= 176 && cb >= 76 && cb <= 129 && val > 35) ||
                          ((hue <= 25 || hue >= 165) && sat >= 30 && sat <= 175 && val >= 55);
            sk[x] = isSkin ? m : 0.0f;
        }
    }
    if (maxX < minX || maxY < minY) {
        minX = w / 4; maxX = (w * 3) / 4;
        minY = h / 8; maxY = (h * 7) / 8;
    }

    const float pw = static_cast<float>(std::max(8, maxX - minX + 1));
    const float ph = static_cast<float>(std::max(8, maxY - minY + 1));
    const float headCx = (minX + maxX) * 0.5f;
    // Upper ~42% of person bounding box corresponds to head + face region
    const float headCy = minY + ph * 0.24f;
    const float headRx = std::max(4.0f, pw * 0.42f);
    const float headRy = std::max(4.0f, ph * 0.24f);
    const float headSplitY = minY + ph * 0.42f;

    cv::Mat out(h, w, CV_32FC1, cv::Scalar(0.0f));
    using K = core::MaskKind;
    for (int y = 0; y < h; ++y) {
        const auto* pgr = bgr.ptr<cv::Vec3b>(y);
        const auto* hs = hsv.ptr<cv::Vec3b>(y);
        const auto* pm = matteSmall.ptr<float>(y);
        const auto* sk = skin.ptr<float>(y);
        auto* dst = out.ptr<float>(y);
        for (int x = 0; x < w; ++x) {
            float m = std::clamp(pm[x], 0.0f, 1.0f);
            float skv = sk[x];
            float dxH = (x - headCx) / headRx;
            float dyH = (y - headCy) / headRy;
            float headBox = std::clamp(1.0f - (dxH * dxH + dyH * dyH - 0.55f), 0.0f, 1.0f);
            float b = pgr[x][0] / 255.0f, g = pgr[x][1] / 255.0f, r = pgr[x][2] / 255.0f;
            float luma = 0.2126f * r + 0.7152f * g + 0.0722f * b;
            int hue = hs[x][0], sat = hs[x][1];

            switch (kind) {
                case K::FaceSkin:
                    dst[x] = skv * headBox;
                    break;
                case K::BodySkin:
                    dst[x] = skv * (y > headSplitY ? 1.0f : (1.0f - headBox));
                    break;
                case K::Eyes: {
                    float eyeBand = std::exp(-std::pow((y - (minY + ph * 0.20f)) / (ph * 0.045f), 2.0f));
                    float eyeSide = (std::abs(dxH) > 0.14f && std::abs(dxH) < 0.72f) ? 1.0f : 0.2f;
                    dst[x] = m * headBox * eyeBand * eyeSide * (skv < 0.5f || luma < 0.45f ? 1.0f : 0.2f);
                    break;
                }
                case K::Eyebrows: {
                    float browBand = std::exp(-std::pow((y - (minY + ph * 0.165f)) / (ph * 0.028f), 2.0f));
                    float darkHair = std::clamp(1.0f - luma * 1.4f, 0.0f, 1.0f);
                    dst[x] = m * headBox * browBand * darkHair;
                    break;
                }
                case K::Lips: {
                    float lipBand = std::exp(-std::pow((y - (minY + ph * 0.305f)) / (ph * 0.032f), 2.0f)) *
                                    std::exp(-std::pow(dxH / 0.38f, 2.0f));
                    float redBias = std::clamp((r - g) * 3.8f + (r - b) * 2.2f, 0.0f, 1.0f);
                    dst[x] = m * lipBand * std::max(redBias, (hue <= 12 || hue >= 160) && sat > 45 ? 0.85f : 0.15f);
                    break;
                }
                case K::Teeth: {
                    float mouthBand = std::exp(-std::pow((y - (minY + ph * 0.305f)) / (ph * 0.025f), 2.0f)) *
                                      std::exp(-std::pow(dxH / 0.30f, 2.0f));
                    float brightNeutral = std::clamp((luma - 0.52f) * 3.0f, 0.0f, 1.0f) *
                                          std::clamp(1.0f - sat / 95.0f, 0.0f, 1.0f);
                    dst[x] = m * mouthBand * brightNeutral;
                    break;
                }
                case K::Hair: {
                    float topCap = (y <= headSplitY && skv < 0.25f) ? 1.0f : 0.0f;
                    float darkOrCrown = (y < minY + ph * 0.15f) ? 1.0f : std::clamp(1.0f - luma * 1.1f, 0.15f, 1.0f);
                    dst[x] = m * topCap * darkOrCrown;
                    break;
                }
                case K::Clothes:
                    dst[x] = m * (y > minY + ph * 0.35f ? (1.0f - skv * 0.9f) : 0.0f);
                    break;
                default:
                    break;
            }
        }
    }

    cv::GaussianBlur(out, out, cv::Size(5, 5), 1.2);
    return out;
}

} // namespace phos::ai
