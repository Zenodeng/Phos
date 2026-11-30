#include "io/image_export.h"
#include "core/half_float.h"
#include "core/soft_proof_engine.h"

#include <windows.h>
#include <objbase.h>
#include <shlwapi.h>
#include <wincodec.h>
#include <opencv2/core.hpp>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <ultrahdr_api.h>

#ifdef PHOS_HAS_EXIV2
#include <exiv2/exiv2.hpp>
#endif

#include <algorithm>
#include <array>
#include <cctype>
#include <cmath>
#include <cstring>
#include <filesystem>
#include <fstream>
#include <limits>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace fs = std::filesystem;

namespace phos::io {

namespace {

fs::path pathFromUtf8(const std::string& utf8) {
    return fs::path(std::u8string_view(reinterpret_cast<const char8_t*>(utf8.data()), utf8.size()));
}

std::wstring utf8ToWide(const std::string& utf8) {
    if (utf8.empty()) return {};
    int needed = MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), nullptr, 0);
    if (needed <= 0) return {};
    std::wstring wide(static_cast<size_t>(needed), L'\0');
    MultiByteToWideChar(CP_UTF8, 0, utf8.data(), static_cast<int>(utf8.size()), wide.data(), needed);
    return wide;
}

cv::Mat downscale(const cv::Mat& rgba, int maxEdge) {
    const int edge = std::max(rgba.cols, rgba.rows);
    if (maxEdge <= 0 || edge <= maxEdge) return rgba;
    const double scale = static_cast<double>(maxEdge) / edge;
    const int w = std::max(1, static_cast<int>(std::lround(rgba.cols * scale)));
    const int h = std::max(1, static_cast<int>(std::lround(rgba.rows * scale)));
    cv::Mat resized;
    cv::resize(rgba, resized, cv::Size{w, h}, 0, 0, cv::INTER_AREA);
    return resized;
}

float srgbToLinear(float v) {
    const float x = std::clamp(v, 0.0f, 1.0f);
    return x <= 0.04045f ? x / 12.92f : std::pow((x + 0.055f) / 1.055f, 2.4f);
}

float linearToSrgb(float value) {
    const float v = std::isfinite(value) ? std::clamp(value, 0.0f, 1.0f) : 0.0f;
    return v <= 0.0031308f ? v * 12.92f : 1.055f * std::pow(v, 1.0f / 2.4f) - 0.055f;
}

float linearToAdobeRgb(float value) {
    const float v = std::isfinite(value) ? std::clamp(value, 0.0f, 1.0f) : 0.0f;
    return std::pow(v, 1.0f / 2.19921875f);
}

bool equalsIgnoreCase(const std::string& a, const char* b) {
    std::string lower;
    lower.reserve(a.size());
    for (unsigned char ch : a) lower.push_back(static_cast<char>(std::tolower(ch)));
    return lower == b;
}

void convertLinearGamutInPlace(cv::Mat& rgba, const std::string& colorSpace) {
    const bool toP3 = equalsIgnoreCase(colorSpace, "displayp3") || equalsIgnoreCase(colorSpace, "p3");
    const bool toAdobe = equalsIgnoreCase(colorSpace, "adobergb") || equalsIgnoreCase(colorSpace, "adobe");
    if (!toP3 && !toAdobe) return;

    // 3x3 linear Rec.709/sRGB -> target RGB (D65)
    static constexpr std::array<std::array<float, 3>, 3> kP3{{
        {{0.8224621f, 0.1775380f, 0.0000000f}},
        {{0.0331941f, 0.9668058f, 0.0000000f}},
        {{0.0170827f, 0.0723974f, 0.9105199f}},
    }};
    static constexpr std::array<std::array<float, 3>, 3> kAdobe{{
        {{0.7151460f, 0.2848540f, 0.0000000f}},
        {{0.0000000f, 1.0000000f, 0.0000000f}},
        {{0.0000000f, 0.0411690f, 0.9588310f}},
    }};
    const auto& m = toP3 ? kP3 : kAdobe;

    for (int y = 0; y < rgba.rows; ++y) {
        float* px = rgba.ptr<float>(y);
        for (int x = 0; x < rgba.cols; ++x, px += 4) {
            const float r = px[0], g = px[1], b = px[2];
            px[0] = m[0][0] * r + m[0][1] * g + m[0][2] * b;
            px[1] = m[1][0] * r + m[1][1] * g + m[1][2] * b;
            px[2] = m[2][0] * r + m[2][1] * g + m[2][2] * b;
        }
    }
}

cv::Mat renderTextWatermarkPatch(const std::string& textUtf8, int targetPxHeight, bool darkText) {
    const std::wstring wideText = utf8ToWide(textUtf8);
    if (wideText.empty() || targetPxHeight <= 0) return {};

    HDC screenDc = GetDC(nullptr);
    HDC memDc = CreateCompatibleDC(screenDc);
    const int fontPx = std::clamp(targetPxHeight, 12, 512);
    HFONT font = CreateFontW(
        -fontPx, 0, 0, 0, FW_SEMIBOLD, FALSE, FALSE, FALSE,
        DEFAULT_CHARSET, OUT_DEFAULT_PRECIS, CLIP_DEFAULT_PRECIS,
        ANTIALIASED_QUALITY, DEFAULT_PITCH | FF_SWISS, L"Segoe UI");
    HGDIOBJ oldFont = SelectObject(memDc, font);

    RECT rc{0, 0, 1, 1};
    DrawTextW(memDc, wideText.c_str(), static_cast<int>(wideText.size()), &rc, DT_SINGLELINE | DT_NOPREFIX | DT_CALCRECT);
    const int pad = std::max(4, fontPx / 6);
    const int w = std::max(8, static_cast<int>(rc.right - rc.left) + pad * 2);
    const int h = std::max(8, static_cast<int>(rc.bottom - rc.top) + pad * 2);

    BITMAPINFO bmi{};
    bmi.bmiHeader.biSize = sizeof(BITMAPINFOHEADER);
    bmi.bmiHeader.biWidth = w;
    bmi.bmiHeader.biHeight = -h; // top-down
    bmi.bmiHeader.biPlanes = 1;
    bmi.bmiHeader.biBitCount = 32;
    bmi.bmiHeader.biCompression = BI_RGB;

    void* bits = nullptr;
    HBITMAP bmp = CreateDIBSection(memDc, &bmi, DIB_RGB_COLORS, &bits, nullptr, 0);
    cv::Mat patch;
    if (bmp && bits) {
        HGDIOBJ oldBmp = SelectObject(memDc, bmp);
        std::memset(bits, 0, static_cast<size_t>(w) * h * 4);
        SetBkMode(memDc, TRANSPARENT);
        SetTextColor(memDc, RGB(255, 255, 255));
        RECT drawRc{pad, pad, w - pad, h - pad};
        DrawTextW(memDc, wideText.c_str(), static_cast<int>(wideText.size()), &drawRc, DT_SINGLELINE | DT_NOPREFIX);
        GdiFlush();

        patch = cv::Mat(h, w, CV_32FC4);
        const float fg = darkText ? 0.025f : 1.0f;
        const auto* src = static_cast<const uint8_t*>(bits);
        for (int y = 0; y < h; ++y) {
            float* dst = patch.ptr<float>(y);
            for (int x = 0; x < w; ++x) {
                const size_t idx = (static_cast<size_t>(y) * w + x) * 4;
                const float cov = std::clamp(src[idx + 1] / 255.0f, 0.0f, 1.0f);
                dst[x * 4 + 0] = fg;
                dst[x * 4 + 1] = fg;
                dst[x * 4 + 2] = fg;
                dst[x * 4 + 3] = cov;
            }
        }
        SelectObject(memDc, oldBmp);
    }
    if (bmp) DeleteObject(bmp);
    SelectObject(memDc, oldFont);
    if (font) DeleteObject(font);
    if (memDc) DeleteDC(memDc);
    if (screenDc) ReleaseDC(nullptr, screenDc);
    return patch;
}

cv::Mat loadImageWatermarkPatch(const std::string& pathUtf8, int targetWidth) {
    if (pathUtf8.empty() || targetWidth <= 0) return {};
    std::ifstream in(pathFromUtf8(pathUtf8), std::ios::binary | std::ios::ate);
    if (!in) return {};
    const auto sz = in.tellg();
    if (sz <= 0 || sz > 64 * 1024 * 1024) return {};
    in.seekg(0);
    std::vector<uint8_t> raw(static_cast<size_t>(sz));
    if (!in.read(reinterpret_cast<char*>(raw.data()), sz)) return {};

    cv::Mat decoded = cv::imdecode(raw, cv::IMREAD_UNCHANGED);
    if (decoded.empty()) return {};

    const double scale = static_cast<double>(targetWidth) / std::max(1, decoded.cols);
    const int targetH = std::max(1, static_cast<int>(std::lround(decoded.rows * scale)));
    cv::Mat resized;
    cv::resize(decoded, resized, cv::Size{targetWidth, targetH}, 0, 0, cv::INTER_AREA);

    cv::Mat f32;
    const float invMax = (resized.depth() == CV_16U) ? (1.0f / 65535.0f) : (1.0f / 255.0f);
    resized.convertTo(f32, CV_32FC(resized.channels()), invMax);

    cv::Mat patch(f32.rows, f32.cols, CV_32FC4);
    for (int y = 0; y < f32.rows; ++y) {
        const float* s = f32.ptr<float>(y);
        float* d = patch.ptr<float>(y);
        for (int x = 0; x < f32.cols; ++x) {
            const float* p = s + x * f32.channels();
            float r = 0, g = 0, b = 0, a = 1.0f;
            if (f32.channels() == 1) {
                r = g = b = srgbToLinear(p[0]);
            } else if (f32.channels() == 3) {
                b = srgbToLinear(p[0]);
                g = srgbToLinear(p[1]);
                r = srgbToLinear(p[2]);
            } else if (f32.channels() == 4) {
                b = srgbToLinear(p[0]);
                g = srgbToLinear(p[1]);
                r = srgbToLinear(p[2]);
                a = std::clamp(p[3], 0.0f, 1.0f);
            }
            d[x * 4 + 0] = r;
            d[x * 4 + 1] = g;
            d[x * 4 + 2] = b;
            d[x * 4 + 3] = a;
        }
    }
    return patch;
}

cv::Mat rotateWatermarkPatch(const cv::Mat& patch, double degrees) {
    if (patch.empty() || std::abs(degrees) < 0.1) return patch;
    const double rad = degrees * (3.14159265358979323846 / 180.0);
    const double c = std::cos(rad);
    const double s = std::sin(rad);
    const double cx = patch.cols * 0.5;
    const double cy = patch.rows * 0.5;
    const int newW = std::max(1, static_cast<int>(std::ceil(std::abs(patch.cols * c) + std::abs(patch.rows * s))));
    const int newH = std::max(1, static_cast<int>(std::ceil(std::abs(patch.cols * s) + std::abs(patch.rows * c))));
    cv::Mat rot(2, 3, CV_64F);
    rot.at<double>(0, 0) = c;
    rot.at<double>(0, 1) = -s;
    rot.at<double>(0, 2) = newW * 0.5 - (c * cx - s * cy);
    rot.at<double>(1, 0) = s;
    rot.at<double>(1, 1) = c;
    rot.at<double>(1, 2) = newH * 0.5 - (s * cx + c * cy);
    cv::Mat out;
    cv::warpAffine(patch, out, rot, cv::Size(newW, newH), cv::INTER_LINEAR, cv::BORDER_CONSTANT, cv::Scalar(0, 0, 0, 0));
    return out;
}

void applyWatermark(cv::Mat& rgbaLinear, const ImageExportOptions& opt) {
    if (!opt.watermarkEnabled) return;
    const double scale = std::clamp(opt.watermarkScale, 0.03, 0.65);
    const float opacity = static_cast<float>(std::clamp(opt.watermarkOpacity, 0.0, 1.0));
    if (opacity <= 0.001f) return;

    cv::Mat patch;
    if (equalsIgnoreCase(opt.watermarkKind, "image")) {
        const int targetW = std::max(16, static_cast<int>(std::lround(rgbaLinear.cols * scale)));
        patch = loadImageWatermarkPatch(opt.watermarkImagePath, targetW);
    } else if (!opt.watermarkText.empty()) {
        const int targetH = std::max(14, static_cast<int>(std::lround(std::min(rgbaLinear.cols, rgbaLinear.rows) * scale * 0.25)));
        patch = renderTextWatermarkPatch(opt.watermarkText, targetH, opt.watermarkDarkText);
    }
    if (patch.empty()) return;

    patch = rotateWatermarkPatch(patch, opt.watermarkRotation);

    const int pos = std::clamp(opt.watermarkPosition, 0, 8);
    const int col = pos % 3;
    const int row = pos / 3;
    const int margin = static_cast<int>(std::lround(std::clamp(opt.watermarkMargin, 0.0, 0.25) * std::min(rgbaLinear.cols, rgbaLinear.rows)));

    int dstX = 0;
    if (col == 0) dstX = margin;
    else if (col == 1) dstX = (rgbaLinear.cols - patch.cols) / 2;
    else dstX = rgbaLinear.cols - patch.cols - margin;

    int dstY = 0;
    if (row == 0) dstY = margin;
    else if (row == 1) dstY = (rgbaLinear.rows - patch.rows) / 2;
    else dstY = rgbaLinear.rows - patch.rows - margin;

    for (int py = 0; py < patch.rows; ++py) {
        const int iy = dstY + py;
        if (iy < 0 || iy >= rgbaLinear.rows) continue;
        const float* pRow = patch.ptr<float>(py);
        float* iRow = rgbaLinear.ptr<float>(iy);
        for (int px = 0; px < patch.cols; ++px) {
            const int ix = dstX + px;
            if (ix < 0 || ix >= rgbaLinear.cols) continue;
            const float a = std::clamp(pRow[px * 4 + 3], 0.0f, 1.0f) * opacity;
            if (a <= 1e-4f) continue;
            float* dst = iRow + ix * 4;
            const float inv = 1.0f - a;
            dst[0] = dst[0] * inv + pRow[px * 4 + 0] * a;
            dst[1] = dst[1] * inv + pRow[px * 4 + 1] * a;
            dst[2] = dst[2] * inv + pRow[px * 4 + 2] * a;
            dst[3] = std::max(dst[3], a);
        }
    }
}

template<typename T>
cv::Mat makeSdrPixels(const cv::Mat& rgba, bool keepAlpha, bool adobeRgbTransfer) {
    const int channels = keepAlpha ? 4 : 3;
    cv::Mat pixels(rgba.rows, rgba.cols, CV_MAKETYPE(cv::DataType<T>::depth, channels));
    const float maximum = static_cast<float>(std::numeric_limits<T>::max());
    auto xfer = adobeRgbTransfer ? linearToAdobeRgb : linearToSrgb;
    for (int y = 0; y < rgba.rows; ++y) {
        const float* src = rgba.ptr<float>(y);
        T* dst = pixels.ptr<T>(y);
        for (int x = 0; x < rgba.cols; ++x, src += 4, dst += channels) {
            dst[0] = cv::saturate_cast<T>(maximum * xfer(src[2]));
            dst[1] = cv::saturate_cast<T>(maximum * xfer(src[1]));
            dst[2] = cv::saturate_cast<T>(maximum * xfer(src[0]));
            if (keepAlpha) dst[3] = cv::saturate_cast<T>(maximum * std::clamp(src[3], 0.0f, 1.0f));
        }
    }
    return pixels;
}

bool checkHdr(uhdr_error_info_t result, std::string& error) {
    if (result.error_code == UHDR_CODEC_OK) return true;
    error = "Ultra HDR JPEG: ";
    error += result.has_detail ? result.detail : std::to_string(result.error_code);
    return false;
}

bool encodeGainMapJpeg(const cv::Mat& rgba, int quality, const std::string& colorSpace,
                       std::vector<uint8_t>& bytes, std::string& error) {
    std::unique_ptr<uhdr_codec_private_t, decltype(&uhdr_release_encoder)> encoder(
        uhdr_create_encoder(), uhdr_release_encoder);
    if (!encoder) {
        error = "Could not initialize the Ultra HDR encoder";
        return false;
    }
    const bool useP3 = equalsIgnoreCase(colorSpace, "displayp3") || equalsIgnoreCase(colorSpace, "p3");
    cv::Mat graded = rgba;
    if (useP3) {
        graded = rgba.clone();
        convertLinearGamutInPlace(graded, "displayP3");
    }

    std::vector<uint16_t> pixels(graded.total() * 4);
    constexpr float maxSignal = 10000.0f / 203.0f;
    for (int y = 0; y < graded.rows; ++y) {
        const float* src = graded.ptr<float>(y);
        uint16_t* dst = pixels.data() + static_cast<size_t>(y) * graded.cols * 4;
        for (int x = 0; x < graded.cols; ++x, src += 4, dst += 4) {
            for (int c = 0; c < 3; ++c) {
                const float v = std::isfinite(src[c]) ? std::clamp(src[c], 0.0f, maxSignal) : 0.0f;
                dst[c] = floatToHalf(v);
            }
            dst[3] = floatToHalf(1.0f);
        }
    }

    uhdr_raw_image_t input{};
    input.fmt = UHDR_IMG_FMT_64bppRGBAHalfFloat;
    input.cg = useP3 ? UHDR_CG_DISPLAY_P3 : UHDR_CG_BT_709;
    input.ct = UHDR_CT_LINEAR;
    input.range = UHDR_CR_FULL_RANGE;
    input.w = static_cast<unsigned>(graded.cols);
    input.h = static_cast<unsigned>(graded.rows);
    input.planes[UHDR_PLANE_PACKED] = pixels.data();
    input.stride[UHDR_PLANE_PACKED] = input.w;
    auto* enc = encoder.get();
    if (!checkHdr(uhdr_enc_set_raw_image(enc, &input, UHDR_HDR_IMG), error) ||
        !checkHdr(uhdr_enc_set_quality(enc, quality, UHDR_BASE_IMG), error) ||
        !checkHdr(uhdr_enc_set_quality(enc, quality, UHDR_GAIN_MAP_IMG), error) ||
        !checkHdr(uhdr_encode(enc), error))
        return false;

    const auto* encoded = uhdr_get_encoded_stream(enc);
    if (!encoded || !encoded->data || encoded->data_sz == 0) {
        error = "The Ultra HDR encoder returned an empty image";
        return false;
    }
    const auto* start = static_cast<const uint8_t*>(encoded->data);
    bytes.assign(start, start + encoded->data_sz);
    return true;
}

bool encodeWicHeifIfSupported(const cv::Mat& bgr8, int quality, std::vector<uint8_t>& bytes, std::string& error) {
    HRESULT coInit = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    const bool needCoUninit = (coInit == S_OK || coInit == S_FALSE);

    IUnknown* probe = nullptr;
    HRESULT probeHr = CoCreateInstance(CLSID_WICHeifEncoder, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&probe));
    if (probe) probe->Release();
    if (FAILED(probeHr)) {
        if (needCoUninit) CoUninitialize();
        error = "HEIC/HEIF export requires Microsoft's HEVC Video Extensions + HEIF Image Extension from Microsoft Store (GPL libx265 is excluded). Export as Gain-Map HDR JPEG or 16-bit Display P3 PNG/TIFF instead.";
        return false;
    }

    IWICImagingFactory* factory = nullptr;
    IWICBitmapEncoder* encoder = nullptr;
    IWICBitmapFrameEncode* frame = nullptr;
    IPropertyBag2* props = nullptr;
    IStream* memStream = nullptr;

    auto cleanup = [&]() {
        if (props) props->Release();
        if (frame) frame->Release();
        if (encoder) encoder->Release();
        if (memStream) memStream->Release();
        if (factory) factory->Release();
        if (needCoUninit) CoUninitialize();
    };

    if (FAILED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory))) ||
        !(memStream = SHCreateMemStream(nullptr, 0)) ||
        FAILED(factory->CreateEncoder(GUID_ContainerFormatHeif, nullptr, &encoder)) ||
        FAILED(encoder->Initialize(memStream, WICBitmapEncoderNoCache)) ||
        FAILED(encoder->CreateNewFrame(&frame, &props))) {
        cleanup();
        error = "Windows WIC HEIF hardware encoder failed to initialize. Export as Gain-Map HDR JPEG or 16-bit Display P3 PNG/TIFF instead.";
        return false;
    }

    if (props) {
        PROPBAG2 option{};
        option.pstrName = const_cast<LPOLESTR>(L"ImageQuality");
        VARIANT var;
        VariantInit(&var);
        var.vt = VT_R4;
        var.fltVal = static_cast<float>(std::clamp(quality, 1, 100)) / 100.0f;
        props->Write(1, &option, &var);
    }

    WICPixelFormatGUID pixFmt = GUID_WICPixelFormat24bppBGR;
    if (FAILED(frame->Initialize(props)) ||
        FAILED(frame->SetSize(static_cast<UINT>(bgr8.cols), static_cast<UINT>(bgr8.rows))) ||
        FAILED(frame->SetPixelFormat(&pixFmt)) ||
        FAILED(frame->WritePixels(static_cast<UINT>(bgr8.rows),
                                  static_cast<UINT>(bgr8.step),
                                  static_cast<UINT>(bgr8.total() * bgr8.elemSize()),
                                  const_cast<BYTE*>(bgr8.data))) ||
        FAILED(frame->Commit()) ||
        FAILED(encoder->Commit())) {
        cleanup();
        error = "Windows WIC HEIF encoder failed (HEVC Video Extension may be missing). Export as Gain-Map HDR JPEG or 16-bit Display P3 PNG/TIFF instead.";
        return false;
    }

    STATSTG stat{};
    LARGE_INTEGER zero{};
    if (SUCCEEDED(memStream->Stat(&stat, STATFLAG_NONAME)) &&
        SUCCEEDED(memStream->Seek(zero, STREAM_SEEK_SET, nullptr)) &&
        stat.cbSize.QuadPart > 0) {
        bytes.resize(static_cast<size_t>(stat.cbSize.QuadPart));
        ULONG readBytes = 0;
        if (FAILED(memStream->Read(bytes.data(), static_cast<ULONG>(bytes.size()), &readBytes))) {
            bytes.clear();
        } else {
            bytes.resize(readBytes);
        }
    }
    cleanup();
    if (bytes.empty()) {
        error = "Windows WIC HEIF encoder returned an empty output stream.";
        return false;
    }
    return true;
}

void applyMetadataToEncodedBytes(std::vector<uint8_t>& bytes, const std::string& sourcePath,
                                 const ImageExportOptions& options, const std::vector<uint8_t>& customIccBytes) {
#ifdef PHOS_HAS_EXIV2
    if (bytes.empty()) return;
    try {
        auto dstImg = Exiv2::ImageFactory::open(bytes.data(), bytes.size());
        if (!dstImg) return;
        dstImg->readMetadata();

        Exiv2::ExifData exif = dstImg->exifData();
        Exiv2::IptcData iptc = dstImg->iptcData();
        Exiv2::XmpData xmp = dstImg->xmpData();

        if (!sourcePath.empty()) {
            std::ifstream srcIn(pathFromUtf8(sourcePath), std::ios::binary | std::ios::ate);
            if (srcIn) {
                const auto sz = srcIn.tellg();
                if (sz > 0 && sz < 512LL * 1024 * 1024) {
                    srcIn.seekg(0);
                    std::vector<uint8_t> srcBytes(static_cast<size_t>(sz));
                    if (srcIn.read(reinterpret_cast<char*>(srcBytes.data()), sz)) {
                        try {
                            auto srcImg = Exiv2::ImageFactory::open(srcBytes.data(), srcBytes.size());
                            if (srcImg) {
                                srcImg->readMetadata();
                                for (const auto& datum : srcImg->exifData()) {
                                    if (datum.key().rfind("Exif.Thumbnail.", 0) == 0) continue;
                                    exif[datum.key()] = datum;
                                }
                                iptc = srcImg->iptcData();
                                if (!options.hdr) {
                                    for (const auto& xd : srcImg->xmpData()) {
                                        xmp[xd.key()] = xd;
                                    }
                                }
                            }
                        } catch (...) {}
                    }
                }
            }
        }

        // Force orientation upright since pixels are already baked upright.
        exif["Exif.Image.Orientation"] = static_cast<uint16_t>(1);

        if (options.stripGPS) {
            for (auto it = exif.begin(); it != exif.end(); ) {
                if (it->key().rfind("Exif.GPSInfo.", 0) == 0) it = exif.erase(it);
                else ++it;
            }
            for (auto it = xmp.begin(); it != xmp.end(); ) {
                if (it->key().find("GPS") != std::string::npos) it = xmp.erase(it);
                else ++it;
            }
        }

        if (!options.copyrightText.empty()) {
            exif["Exif.Image.Copyright"] = options.copyrightText;
        }

        if (!customIccBytes.empty()) {
            exif["Exif.Photo.ColorSpace"] = static_cast<uint16_t>(65535);
            Exiv2::DataBuf iccBuf(customIccBytes.data(), customIccBytes.size());
            dstImg->setIccProfile(std::move(iccBuf), true);
        } else if (equalsIgnoreCase(options.colorSpace, "srgb")) {
            exif["Exif.Photo.ColorSpace"] = static_cast<uint16_t>(1);
        } else {
            exif["Exif.Photo.ColorSpace"] = static_cast<uint16_t>(65535);
        }

        dstImg->setExifData(exif);
        if (!iptc.empty()) dstImg->setIptcData(iptc);
        if (!xmp.empty()) dstImg->setXmpData(xmp);
        dstImg->writeMetadata();

        const size_t newSize = dstImg->io().size();
        const Exiv2::byte* ptr = dstImg->io().mmap();
        if (ptr && newSize > 0) {
            bytes.assign(ptr, ptr + newSize);
        }
    } catch (...) {
        // Keep encoded image intact if metadata write is unsupported for a container edge case.
    }
#else
    (void)bytes;
    (void)sourcePath;
    (void)options;
    (void)customIccBytes;
#endif
}

bool writeImageAtomically(const fs::path& path, const std::vector<uint8_t>& bytes, std::string& error) {
    GUID guid{};
    wchar_t id[39]{};
    if (FAILED(CoCreateGuid(&guid)) || StringFromGUID2(guid, id, static_cast<int>(std::size(id))) == 0) {
        error = "Could not reserve a temporary file for export";
        return false;
    }
    const fs::path temp = path.parent_path() / (std::wstring(L".phos-") + id + L".tmp");
    bool success = false;
    {
        std::ofstream out(temp, std::ios::binary | std::ios::trunc);
        out.write(reinterpret_cast<const char*>(bytes.data()), static_cast<std::streamsize>(bytes.size()));
        out.close();
        success = out.good();
    }
    if (success && MoveFileExW(temp.c_str(), path.c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
        return true;
    std::error_code ignored;
    fs::remove(temp, ignored);
    error = "Could not write the exported image";
    return false;
}

} // namespace

bool encodeImageFile(const std::string& path, const std::string& sourcePath, int width, int height,
                     const std::vector<float>& rgbaLinear, const ImageExportOptions& options, std::string& error) {
    if (width <= 0 || height <= 0 || rgbaLinear.size() != static_cast<size_t>(width) * height * 4) {
        error = "Invalid export image dimensions or buffer";
        return false;
    }

    try {
        const auto output = pathFromUtf8(path);
        if (!sourcePath.empty()) {
            std::error_code ec;
            if (fs::equivalent(pathFromUtf8(sourcePath), output, ec)) {
                error = "Choose a different path from the source photo";
                return false;
            }
        }
        auto ext = output.extension().string();
        for (char& c : ext) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
        const bool jpeg = ext == ".jpg" || ext == ".jpeg";
        const bool pngOrTiff = ext == ".png" || ext == ".tif" || ext == ".tiff";
        const bool heic = ext == ".heic" || ext == ".heif";
        if (options.foregroundCutout && !pngOrTiff) {
            error = "The foreground cutout requires a PNG or TIFF destination";
            return false;
        }
        if ((!jpeg && !pngOrTiff && !heic) || (options.hdr && !jpeg)) {
            error = options.hdr ? "Gain-map HDR export requires a JPEG destination" : "Unsupported output format";
            return false;
        }

        const int quality = static_cast<int>(std::lround(std::clamp(options.quality, 0.01, 1.0) * 100.0));
        cv::Mat rgba(height, width, CV_32FC4, const_cast<float*>(rgbaLinear.data()));
        rgba = downscale(rgba, options.maxEdge);
        if (options.watermarkEnabled) {
            rgba = rgba.clone();
            applyWatermark(rgba, options);
        }

        std::vector<uint8_t> bytes;
        std::vector<uint8_t> embeddedIccBytes;
        if (options.hdr) {
            if (!encodeGainMapJpeg(rgba, quality, options.colorSpace, bytes, error)) return false;
        } else if (heic) {
            cv::Mat graded = rgba.clone();
            convertLinearGamutInPlace(graded, options.colorSpace);
            const bool adobe = equalsIgnoreCase(options.colorSpace, "adobergb") || equalsIgnoreCase(options.colorSpace, "adobe");
            cv::Mat bgr8 = makeSdrPixels<uint8_t>(graded, false, adobe);
            if (!encodeWicHeifIfSupported(bgr8, quality, bytes, error)) return false;
        } else {
            const bool keepAlpha = pngOrTiff && (options.keepAlpha || options.foregroundCutout);
            const int bitDepth = (pngOrTiff && options.depth == 16) ? 16 : 8;
            cv::Mat pixels;

            bool usedCustomIcc = false;
            if (!options.customICCProfilePath.empty()) {
                fs::path iccPath = pathFromUtf8(options.customICCProfilePath);
                std::error_code ec;
                if (!fs::exists(iccPath, ec) && !options.userIccDirectory.empty()) {
                    iccPath = pathFromUtf8(options.userIccDirectory) / iccPath.filename();
                }
                if (fs::exists(iccPath, ec)) {
                    cv::Mat contig = rgba.isContinuous() ? rgba : rgba.clone();
                    std::vector<uint8_t> encBuf;
                    int outCh = 3;
                    std::string iccErr;
                    if (phos::core::SoftProofEngine::convertLinearRgbaToCustomIcc(
                            reinterpret_cast<const float*>(contig.data), contig.cols, contig.rows,
                            iccPath, bitDepth, keepAlpha, embeddedIccBytes, encBuf, outCh, iccErr)) {
                        int cvType = (bitDepth == 16) ? CV_MAKETYPE(CV_16U, outCh) : CV_MAKETYPE(CV_8U, outCh);
                        pixels = cv::Mat(contig.rows, contig.cols, cvType);
                        std::memcpy(pixels.data, encBuf.data(), encBuf.size());
                        usedCustomIcc = true;
                    }
                }
            }

            if (!usedCustomIcc) {
                cv::Mat graded = rgba;
                const bool needGamut = !equalsIgnoreCase(options.colorSpace, "srgb") && !options.colorSpace.empty();
                if (needGamut) {
                    graded = rgba.clone();
                    convertLinearGamutInPlace(graded, options.colorSpace);
                }
                const bool adobe = equalsIgnoreCase(options.colorSpace, "adobergb") || equalsIgnoreCase(options.colorSpace, "adobe");
                pixels = (bitDepth == 16)
                    ? makeSdrPixels<uint16_t>(graded, keepAlpha, adobe)
                    : makeSdrPixels<uint8_t>(graded, keepAlpha, adobe);
            }

            const std::vector<int> params = jpeg ? std::vector<int>{cv::IMWRITE_JPEG_QUALITY, quality} : std::vector<int>{};
            if (!cv::imencode(ext, pixels, bytes, params) || bytes.empty()) {
                error = "Could not encode the exported image";
                return false;
            }
        }

        if (!heic) {
            applyMetadataToEncodedBytes(bytes, sourcePath, options, embeddedIccBytes);
        }
        return writeImageAtomically(output, bytes, error);
    } catch (const std::exception& e) {
        error = e.what();
        return false;
    }
}

} // namespace phos::io
