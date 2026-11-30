#include "io/raw_decoder.h"
#include <windows.h>
#include <wincodec.h>
#include <wrl/client.h>
#include <libraw/libraw.h>
#include <libheif/heif.h>
#include <opencv2/imgcodecs.hpp>
#include <opencv2/imgproc.hpp>
#include <algorithm>
#include <cctype>
#include <cmath>
#include <filesystem>
#include <fstream>
#include <memory>

namespace fs = std::filesystem;
using Microsoft::WRL::ComPtr;

namespace phos::io {

static std::wstring utf8ToWide(const std::string& s) {
    if (s.empty()) return {};
    int n = MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, nullptr, 0);
    std::wstring w(n > 0 ? n - 1 : 0, L'\0');
    if (n > 1) MultiByteToWideChar(CP_UTF8, 0, s.c_str(), -1, w.data(), n);
    return w;
}

static inline float srgbToLinear1(float v) {
    float a = std::max(v, 0.0f);
    return a <= 0.04045f ? a / 12.92f : std::pow((a + 0.055f) / 1.055f, 2.4f);
}

static std::string lowerExt(const std::string& utf8Path) {
    auto ext = fs::path(utf8ToWide(utf8Path)).extension().string();
    for (auto& ch : ext) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    if (!ext.empty() && ext[0] == '.') ext.erase(ext.begin());
    return ext;
}

bool isRawExtension(const std::string& utf8Path) {
    const std::string e = lowerExt(utf8Path);
    static const char* kRaw[] = {"arw","cr2","cr3","nef","nrw","raf","orf","rw2","dng","pef","erf","sr2","srf","srw"};
    for (const char* r : kRaw) if (e == r) return true;
    return false;
}

static bool decodeWithLibRaw(const std::wstring& wPath, bool /*rawEmbeddedLens*/, int highlightMode, DecodedImage& out, std::string& err) {
    LibRaw raw;
    int rc = raw.open_file(wPath.c_str());
    if (rc != LIBRAW_SUCCESS) {
        err = std::string("LibRaw open_file failed: ") + libraw_strerror(rc);
        return false;
    }
    rc = raw.unpack();
    if (rc != LIBRAW_SUCCESS) {
        err = std::string("LibRaw unpack failed: ") + libraw_strerror(rc);
        return false;
    }

    out.isRaw = true;
    out.cameraMake = raw.imgdata.idata.make;
    out.cameraModel = raw.imgdata.idata.model;
    out.lensModel = raw.imgdata.lens.Lens;
    out.iso = raw.imgdata.other.iso_speed;
    out.shutterSeconds = raw.imgdata.other.shutter;
    out.aperture = raw.imgdata.other.aperture;
    out.focalLengthMm = raw.imgdata.other.focal_len;

    auto& p = raw.imgdata.params;
    p.use_camera_wb = 1;
    p.use_auto_wb = 0;
    p.output_color = 1; // sRGB primaries
    p.output_bps = 16;
    p.gamm[0] = 1.0;
    p.gamm[1] = 1.0; // linear
    p.no_auto_bright = 1;
    p.highlight = std::clamp(highlightMode, 0, 9);
    p.user_qual = 3; // AHD

    rc = raw.dcraw_process();
    if (rc != LIBRAW_SUCCESS) {
        err = std::string("LibRaw dcraw_process failed: ") + libraw_strerror(rc);
        return false;
    }

    int memErr = 0;
    libraw_processed_image_t* mem = raw.dcraw_make_mem_image(&memErr);
    if (!mem || mem->type != LIBRAW_IMAGE_BITMAP || mem->colors != 3 || mem->bits != 16) {
        if (mem) LibRaw::dcraw_clear_mem(mem);
        err = "LibRaw dcraw_make_mem_image unexpected format";
        return false;
    }
    raw.recycle(); // Release LibRaw internal RAW buffers before allocating output RGBA32F to cut peak RAM!

    out.width = mem->width;
    out.height = mem->height;
    const size_t pxCount = static_cast<size_t>(out.width) * static_cast<size_t>(out.height);
    out.rgbaLinear.resize(pxCount * 4);
    const uint16_t* src = reinterpret_cast<const uint16_t*>(mem->data);
    constexpr float inv65535 = 1.0f / 65535.0f;
    for (size_t i = 0; i < pxCount; ++i) {
        out.rgbaLinear[i * 4 + 0] = static_cast<float>(src[i * 3 + 0]) * inv65535;
        out.rgbaLinear[i * 4 + 1] = static_cast<float>(src[i * 3 + 1]) * inv65535;
        out.rgbaLinear[i * 4 + 2] = static_cast<float>(src[i * 3 + 2]) * inv65535;
        out.rgbaLinear[i * 4 + 3] = 1.0f;
    }
    LibRaw::dcraw_clear_mem(mem);
    return true;
}

static void decodeEmbeddedDepth(const heif_image_handle* primary, DecodedImage& output) {
    heif_item_id id{};
    if (heif_image_handle_get_list_of_depth_image_IDs(primary, &id, 1) != 1) return;
    heif_image_handle* handle = nullptr;
    if (heif_image_handle_get_depth_image_handle(primary, id, &handle).code != heif_error_Ok || !handle) return;
    std::unique_ptr<heif_image_handle, decltype(&heif_image_handle_release)> depthHandle(handle, heif_image_handle_release);
    heif_image* image = nullptr;
    if (heif_decode_image(handle, &image, heif_colorspace_monochrome, heif_chroma_monochrome, nullptr).code != heif_error_Ok || !image) return;
    std::unique_ptr<heif_image, decltype(&heif_image_release)> depthImage(image, heif_image_release);
    int stride = 0;
    const auto* bytes = heif_image_get_plane_readonly(image, heif_channel_Y, &stride);
    const int width = heif_image_get_width(image, heif_channel_Y), height = heif_image_get_height(image, heif_channel_Y);
    const int bits = heif_image_get_bits_per_pixel_range(image, heif_channel_Y);
    if (!bytes || width <= 0 || height <= 0 || bits < 1 || bits > 16 || stride < width * (bits > 8 ? 2 : 1)) return;

    const heif_depth_representation_info* representation = nullptr;
    bool inverse = true; // Apple disparity and HEVC auxiliary depth default to larger values near the camera.
    if (heif_image_handle_get_depth_image_representation_info(primary, id, &representation) && representation) {
        inverse = representation->depth_representation_type != heif_depth_representation_type_uniform_Z;
        heif_depth_representation_info_free(representation);
    }
    std::vector<float> depth(static_cast<size_t>(width) * height);
    const unsigned maxValue = (1u << bits) - 1;
    std::vector<size_t> histogram(maxValue + 1);
    for (int y = 0; y < height; ++y) {
        const auto* row = bytes + static_cast<size_t>(y) * stride;
        const auto* words = reinterpret_cast<const uint16_t*>(row);
        for (int x = 0; x < width; ++x) {
            const unsigned value = std::min(maxValue, static_cast<unsigned>(bits > 8 ? words[x] : row[x]));
            depth[static_cast<size_t>(y) * width + x] = static_cast<float>(value);
            ++histogram[value];
        }
    }
    auto percentile = [&](size_t rank) {
        size_t seen = 0;
        for (unsigned value = 0; value < histogram.size(); ++value) {
            seen += histogram[value];
            if (seen > rank) return static_cast<float>(value);
        }
        return static_cast<float>(maxValue);
    };
    float min = percentile(depth.size() / 100), max = percentile(depth.size() - 1 - depth.size() / 100);
    if (max <= min) {
        min = percentile(0);
        max = percentile(depth.size() - 1);
    }
    if (max <= min) return;
    for (float& v : depth) {
        v = std::clamp((v - min) / (max - min), 0.0f, 1.0f);
        if (inverse) v = 1.0f - v;
    }
    output.depth = std::move(depth);
    output.depthWidth = width;
    output.depthHeight = height;
    output.hasDisparity = true;
}

static bool decodeWithLibHeif(const std::wstring& wPath, DecodedImage& out, std::string& err) {
    std::ifstream ifs(fs::path(wPath), std::ios::binary | std::ios::ate);
    if (!ifs) {
        err = "Cannot open HEIF/AVIF file";
        return false;
    }
    auto sz = ifs.tellg();
    if (sz <= 0 || sz > (512LL * 1024 * 1024)) {
        err = "Invalid or empty HEIF/AVIF file size";
        return false;
    }
    std::vector<uint8_t> bytes(static_cast<size_t>(sz));
    ifs.seekg(0);
    if (!ifs.read(reinterpret_cast<char*>(bytes.data()), sz)) {
        err = "Failed reading HEIF/AVIF file";
        return false;
    }

    heif_context* ctx = heif_context_alloc();
    if (!ctx) {
        err = "heif_context_alloc failed";
        return false;
    }
    heif_error he = heif_context_read_from_memory_without_copy(ctx, bytes.data(), bytes.size(), nullptr);
    if (he.code != heif_error_Ok) {
        err = he.message ? he.message : "heif_context_read failed";
        heif_context_free(ctx);
        return false;
    }

    heif_image_handle* handle = nullptr;
    he = heif_context_get_primary_image_handle(ctx, &handle);
    if (he.code != heif_error_Ok || !handle) {
        err = "heif_context_get_primary_image_handle failed";
        heif_context_free(ctx);
        return false;
    }

    int bpp = heif_image_handle_get_luma_bits_per_pixel(handle);
    bool isHdr = bpp > 8;
    heif_chroma chroma = isHdr ? heif_chroma_interleaved_RRGGBBAA_LE : heif_chroma_interleaved_RGBA;
    heif_image* himg = nullptr;
    he = heif_decode_image(handle, &himg, heif_colorspace_RGB, chroma, nullptr);
    if (he.code != heif_error_Ok || !himg) {
        err = he.message ? he.message : "heif_decode_image failed";
        heif_image_handle_release(handle);
        heif_context_free(ctx);
        return false;
    }

    out.width = heif_image_get_width(himg, heif_channel_interleaved);
    out.height = heif_image_get_height(himg, heif_channel_interleaved);
    int stride = 0;
    const uint8_t* plane = heif_image_get_plane_readonly(himg, heif_channel_interleaved, &stride);
    const int minStride = out.width * (isHdr ? 8 : 4);
    if (!plane || out.width <= 0 || out.height <= 0 || stride < minStride) {
        err = "Invalid decoded HEIF/AVIF image plane";
        heif_image_release(himg);
        heif_image_handle_release(handle);
        heif_context_free(ctx);
        return false;
    }
    out.rgbaLinear.resize(static_cast<size_t>(out.width) * static_cast<size_t>(out.height) * 4);

    if (isHdr) {
        float maxVal = static_cast<float>((1 << std::min(bpp, 16)) - 1);
        for (int y = 0; y < out.height; ++y) {
            const uint16_t* row = reinterpret_cast<const uint16_t*>(plane + static_cast<size_t>(y) * stride);
            float* dst = out.rgbaLinear.data() + static_cast<size_t>(y) * out.width * 4;
            for (int x = 0; x < out.width; ++x) {
                dst[x * 4 + 0] = srgbToLinear1(static_cast<float>(row[x * 4 + 0]) / maxVal);
                dst[x * 4 + 1] = srgbToLinear1(static_cast<float>(row[x * 4 + 1]) / maxVal);
                dst[x * 4 + 2] = srgbToLinear1(static_cast<float>(row[x * 4 + 2]) / maxVal);
                dst[x * 4 + 3] = static_cast<float>(row[x * 4 + 3]) / maxVal;
            }
        }
    } else {
        for (int y = 0; y < out.height; ++y) {
            const uint8_t* row = plane + static_cast<size_t>(y) * stride;
            float* dst = out.rgbaLinear.data() + static_cast<size_t>(y) * out.width * 4;
            for (int x = 0; x < out.width; ++x) {
                dst[x * 4 + 0] = srgbToLinear1(static_cast<float>(row[x * 4 + 0]) / 255.0f);
                dst[x * 4 + 1] = srgbToLinear1(static_cast<float>(row[x * 4 + 1]) / 255.0f);
                dst[x * 4 + 2] = srgbToLinear1(static_cast<float>(row[x * 4 + 2]) / 255.0f);
                dst[x * 4 + 3] = static_cast<float>(row[x * 4 + 3]) / 255.0f;
            }
        }
    }

    decodeEmbeddedDepth(handle, out);
    heif_image_release(himg);
    heif_image_handle_release(handle);
    heif_context_free(ctx);
    return true;
}

static bool decodeWithWIC(const std::wstring& wPath, DecodedImage& out, std::string& err) {
    const HRESULT apartment = CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    if (FAILED(apartment) && apartment != RPC_E_CHANGED_MODE) {
        err = "WIC COM initialization failed";
        return false;
    }
    struct ComApartment {
        HRESULT status;
        ~ComApartment() { if (SUCCEEDED(status)) CoUninitialize(); }
    } comScope{apartment};
    ComPtr<IWICImagingFactory> factory;
    HRESULT hr = CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&factory));
    if (FAILED(hr)) { err = "WIC factory creation failed"; return false; }

    ComPtr<IWICBitmapDecoder> decoder;
    hr = factory->CreateDecoderFromFilename(wPath.c_str(), nullptr, GENERIC_READ, WICDecodeMetadataCacheOnDemand, &decoder);
    if (FAILED(hr)) { err = "WIC decoder failed"; return false; }

    ComPtr<IWICBitmapFrameDecode> frame;
    hr = decoder->GetFrame(0, &frame);
    if (FAILED(hr)) { err = "WIC GetFrame failed"; return false; }

    // Apply EXIF Orientation if present
    UINT orientation = 1;
    ComPtr<IWICMetadataQueryReader> meta;
    if (SUCCEEDED(frame->GetMetadataQueryReader(&meta))) {
        PROPVARIANT pv;
        PropVariantInit(&pv);
        if (SUCCEEDED(meta->GetMetadataByName(L"/app1/ifd/{ushort=274}", &pv)) ||
            SUCCEEDED(meta->GetMetadataByName(L"/ifd/{ushort=274}", &pv))) {
            if (pv.vt == VT_UI2) orientation = pv.uiVal;
        }
        PropVariantClear(&pv);
    }

    ComPtr<IWICBitmapSource> src = frame;
    if (orientation > 1 && orientation <= 8) {
        ComPtr<IWICBitmapFlipRotator> rot;
        if (SUCCEEDED(factory->CreateBitmapFlipRotator(&rot))) {
            WICBitmapTransformOptions opt = WICBitmapTransformRotate0;
            switch (orientation) {
                case 2: opt = WICBitmapTransformFlipHorizontal; break;
                case 3: opt = WICBitmapTransformRotate180; break;
                case 4: opt = WICBitmapTransformFlipVertical; break;
                case 5: opt = static_cast<WICBitmapTransformOptions>(WICBitmapTransformRotate90 | WICBitmapTransformFlipHorizontal); break;
                case 6: opt = WICBitmapTransformRotate90; break;
                case 7: opt = static_cast<WICBitmapTransformOptions>(WICBitmapTransformRotate270 | WICBitmapTransformFlipHorizontal); break;
                case 8: opt = WICBitmapTransformRotate270; break;
                default: break;
            }
            if (SUCCEEDED(rot->Initialize(frame.Get(), opt))) {
                src = rot;
            }
        }
    }

    ComPtr<IWICFormatConverter> conv;
    hr = factory->CreateFormatConverter(&conv);
    if (FAILED(hr)) { err = "WIC CreateFormatConverter failed"; return false; }
    hr = conv->Initialize(src.Get(), GUID_WICPixelFormat64bppRGBA, WICBitmapDitherTypeNone, nullptr, 0.0, WICBitmapPaletteTypeCustom);
    if (FAILED(hr)) { err = "WIC format conversion failed"; return false; }

    UINT w = 0, h = 0;
    conv->GetSize(&w, &h);
    out.width = static_cast<int>(w);
    out.height = static_cast<int>(h);

    std::vector<uint16_t> buf(static_cast<size_t>(w) * static_cast<size_t>(h) * 4);
    hr = conv->CopyPixels(nullptr, w * 4 * sizeof(uint16_t), static_cast<UINT>(buf.size() * sizeof(uint16_t)),
                          reinterpret_cast<BYTE*>(buf.data()));
    if (FAILED(hr)) { err = "WIC CopyPixels failed"; return false; }

    out.rgbaLinear.resize(buf.size());
    constexpr float inv65535 = 1.0f / 65535.0f;
    for (size_t i = 0; i < static_cast<size_t>(w) * static_cast<size_t>(h); ++i) {
        out.rgbaLinear[i * 4 + 0] = srgbToLinear1(static_cast<float>(buf[i * 4 + 0]) * inv65535);
        out.rgbaLinear[i * 4 + 1] = srgbToLinear1(static_cast<float>(buf[i * 4 + 1]) * inv65535);
        out.rgbaLinear[i * 4 + 2] = srgbToLinear1(static_cast<float>(buf[i * 4 + 2]) * inv65535);
        out.rgbaLinear[i * 4 + 3] = static_cast<float>(buf[i * 4 + 3]) * inv65535;
    }
    return true;
}

bool decodeImageFile(const std::string& utf8Path, bool rawEmbeddedLens, int libRawHighlightMode, DecodedImage& outImg, std::string& outError) {
    outImg = DecodedImage{};
    std::wstring wPath = utf8ToWide(utf8Path);
    std::string ext = lowerExt(utf8Path);

    if (isRawExtension(utf8Path)) {
        if (decodeWithLibRaw(wPath, rawEmbeddedLens, libRawHighlightMode, outImg, outError)) return true;
        // Fallback to WIC if raw codec installed
    }
    if (ext == "heic" || ext == "heif" || ext == "hif" || ext == "avif") {
        if (decodeWithLibHeif(wPath, outImg, outError)) return true;
    }
    if (decodeWithWIC(wPath, outImg, outError)) return true;
    return false;
}

bool decodeImageFile(const std::string& utf8Path, bool rawEmbeddedLens, DecodedImage& outImg, std::string& outError) {
    return decodeImageFile(utf8Path, rawEmbeddedLens, 5, outImg, outError);
}

} // namespace phos::io
