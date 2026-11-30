#include "core/clut_library.h"
#include <opencv2/imgcodecs.hpp>
#include <nlohmann/json.hpp>
#include <algorithm>
#include <cctype>
#include <cmath>
#include <fstream>
#include <sstream>

namespace fs = std::filesystem;

namespace phos::core {

static std::string toLower(std::string s) {
    for (auto& ch : s) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    return s;
}

static std::string utf8FromPath(const fs::path& p) {
    auto u8 = p.u8string();
    return std::string(reinterpret_cast<const char*>(u8.data()), u8.size());
}

static void stripUtf8Bom(std::string& s) {
    while (s.size() >= 3 &&
           static_cast<unsigned char>(s[0]) == 0xEF &&
           static_cast<unsigned char>(s[1]) == 0xBB &&
           static_cast<unsigned char>(s[2]) == 0xBF) {
        s.erase(0, 3);
    }
}

static bool is3DCubeFile(const fs::path& path) {
    std::ifstream ifs(path, std::ios::binary);
    if (!ifs) return false;
    std::string head(16384, '\0');
    ifs.read(head.data(), static_cast<std::streamsize>(head.size()));
    head.resize(static_cast<size_t>(ifs.gcount()));
    stripUtf8Bom(head);
    std::string upper = head;
    for (auto& ch : upper) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));
    return upper.find("LUT_3D_SIZE") != std::string::npos && upper.find("LUT_1D_SIZE") == std::string::npos;
}

void ClutLibrary::setSearchDirectories(std::vector<fs::path> dirs) {
    std::lock_guard<std::mutex> lk(mutex_);
    dirs_ = std::move(dirs);
    scanned_ = false;
    orderedNames_.clear();
    entries_.clear();
}

void ClutLibrary::invalidate() {
    std::lock_guard<std::mutex> lk(mutex_);
    scanned_ = false;
    orderedNames_.clear();
    entries_.clear();
    gpuLru_.clear();
}

void ClutLibrary::clearGpuCache() {
    std::lock_guard<std::mutex> lk(mutex_);
    gpuLru_.clear();
}

void ClutLibrary::ensureScanned() {
    if (scanned_) return;
    scanned_ = true;
    orderedNames_.clear();
    entries_.clear();

    for (const auto& baseRaw : dirs_) {
        std::error_code ec;
        if (baseRaw.empty() || !fs::exists(baseRaw, ec)) continue;
        fs::path base = fs::weakly_canonical(baseRaw, ec);
        if (ec) base = baseRaw;
        for (fs::recursive_directory_iterator it(base, fs::directory_options::skip_permission_denied, ec), end;
             it != end; it.increment(ec)) {
            if (ec) continue;
            if (!it->is_regular_file(ec)) continue;
            auto ext = toLower(it->path().extension().string());
            if (ext == ".cube") {
                if (!is3DCubeFile(it->path())) continue;
            } else if (ext != ".png" && ext != ".tif" && ext != ".tiff") {
                continue;
            }

            std::error_code relEc;
            fs::path resolvedItem = fs::weakly_canonical(it->path(), relEc);
            if (relEc) resolvedItem = it->path();
            auto rel = fs::relative(resolvedItem, base, relEc);
            std::string display = !relEc ? utf8FromPath(rel) : utf8FromPath(it->path().filename());
            std::replace(display.begin(), display.end(), '\\', '/');
            // Also index extension-less alias for backwards compatibility with older Windows sidecars
            std::string stemDisplay = !relEc ? utf8FromPath(fs::path(rel).replace_extension("")) : utf8FromPath(it->path().stem());
            std::replace(stemDisplay.begin(), stemDisplay.end(), '\\', '/');

            if (entries_.find(display) == entries_.end()) {
                Entry e;
                e.name = display;
                e.path = resolvedItem;
                entries_[display] = e;
                if (stemDisplay != display && entries_.find(stemDisplay) == entries_.end()) {
                    entries_[stemDisplay] = e;
                }
                orderedNames_.push_back(display);
            }
        }
    }
    std::sort(orderedNames_.begin(), orderedNames_.end(), [](const std::string& a, const std::string& b) {
        return toLower(a) < toLower(b);
    });
}

std::vector<std::string> ClutLibrary::listNames() {
    std::lock_guard<std::mutex> lk(mutex_);
    ensureScanned();
    return orderedNames_;
}

std::string ClutLibrary::listNamesJson() {
    auto names = listNames();
    return nlohmann::json(names).dump();
}

bool ClutLibrary::importLutFile(const fs::path& sourcePath, std::string& outRelativeName, std::string& outError) {
    outRelativeName.clear();
    outError.clear();
    std::error_code ec;
    if (!fs::is_regular_file(sourcePath, ec)) {
        outError = "LUT file does not exist";
        return false;
    }
    auto ext = toLower(sourcePath.extension().string());
    if (ext != ".cube" && ext != ".png" && ext != ".tif" && ext != ".tiff") {
        outError = "Only .cube, .png, .tif, .tiff LUT files are supported";
        return false;
    }
    ClutTable3D probe;
    if (ext == ".cube") {
        if (!is3DCubeFile(sourcePath) || !loadCubeFile(sourcePath, probe, outError)) {
            if (outError.empty()) outError = "Invalid 3D .cube LUT file";
            return false;
        }
    } else {
        if (!loadHaldImageFile(sourcePath, probe, outError)) {
            if (outError.empty()) outError = "Invalid HALD CLUT image";
            return false;
        }
    }

    fs::path root;
    {
        std::lock_guard<std::mutex> lk(mutex_);
        if (!dirs_.empty()) root = dirs_.front();
    }
    if (root.empty()) {
        outError = "No CLUT root directory configured";
        return false;
    }
    fs::path targetDir = root / fs::path(u8"我的LUT") / fs::path(u8"已导入");
    fs::create_directories(targetDir, ec);
    if (ec) {
        outError = "Cannot create LUT import folder: " + ec.message();
        return false;
    }

    fs::path dest = targetDir / sourcePath.filename();
    if (fs::exists(dest, ec)) {
        auto stem = sourcePath.stem();
        for (int n = 2; n < 1000 && fs::exists(dest, ec); ++n) {
            dest = targetDir / (stem.wstring() + L"-" + std::to_wstring(n) + sourcePath.extension().wstring());
        }
    }
    fs::copy_file(sourcePath, dest, fs::copy_options::overwrite_existing, ec);
    if (ec) {
        outError = "Failed copying LUT file: " + ec.message();
        return false;
    }

    invalidate();
    fs::path resolvedRoot = fs::weakly_canonical(root, ec);
    if (ec) resolvedRoot = root;
    fs::path resolvedDest = fs::weakly_canonical(dest, ec);
    if (ec) resolvedDest = dest;
    auto rel = fs::relative(resolvedDest, resolvedRoot, ec);
    outRelativeName = !ec ? utf8FromPath(rel) : utf8FromPath(dest.filename());
    std::replace(outRelativeName.begin(), outRelativeName.end(), '\\', '/');
    return true;
}

ClutTable3D ClutLibrary::resampleTo64(const std::vector<float>& srcRgb, int n,
                                      const std::array<float, 3>& domMin,
                                      const std::array<float, 3>& domMax) {
    ClutTable3D out;
    out.size = 64;
    out.rgba32f.resize(64ULL * 64ULL * 64ULL * 4ULL, 1.0f);
    if (n <= 1 || static_cast<int>(srcRgb.size()) < n * n * n * 3) return out;

    auto at = [&](int r, int g, int b, int c) -> float {
        int rr = std::clamp(r, 0, n - 1);
        int gg = std::clamp(g, 0, n - 1);
        int bb = std::clamp(b, 0, n - 1);
        size_t idx = (static_cast<size_t>(rr) + static_cast<size_t>(gg) * n + static_cast<size_t>(bb) * n * n) * 3ULL;
        return srcRgb[idx + c];
    };

    const float spanR = std::max(domMax[0] - domMin[0], 1e-6f);
    const float spanG = std::max(domMax[1] - domMin[1], 1e-6f);
    const float spanB = std::max(domMax[2] - domMin[2], 1e-6f);
    const float lastN = static_cast<float>(n - 1);

    for (int b = 0; b < 64; ++b) {
        float nb = std::clamp((static_cast<float>(b) / 63.0f - domMin[2]) / spanB, 0.0f, 1.0f);
        float fb = nb * lastN;
        int b0 = static_cast<int>(std::floor(fb));
        int b1 = std::min(b0 + 1, n - 1);
        float tb = fb - b0;

        for (int g = 0; g < 64; ++g) {
            float ng = std::clamp((static_cast<float>(g) / 63.0f - domMin[1]) / spanG, 0.0f, 1.0f);
            float fg = ng * lastN;
            int g0 = static_cast<int>(std::floor(fg));
            int g1 = std::min(g0 + 1, n - 1);
            float tg = fg - g0;

            for (int r = 0; r < 64; ++r) {
                float nr = std::clamp((static_cast<float>(r) / 63.0f - domMin[0]) / spanR, 0.0f, 1.0f);
                float fr = nr * lastN;
                int r0 = static_cast<int>(std::floor(fr));
                int r1 = std::min(r0 + 1, n - 1);
                float tr = fr - r0;

                size_t dstIdx = (static_cast<size_t>(r) + static_cast<size_t>(g) * 64 + static_cast<size_t>(b) * 64 * 64) * 4ULL;
                for (int c = 0; c < 3; ++c) {
                    float c000 = at(r0, g0, b0, c), c100 = at(r1, g0, b0, c);
                    float c010 = at(r0, g1, b0, c), c110 = at(r1, g1, b0, c);
                    float c001 = at(r0, g0, b1, c), c101 = at(r1, g0, b1, c);
                    float c011 = at(r0, g1, b1, c), c111 = at(r1, g1, b1, c);

                    float c00 = c000 * (1.0f - tr) + c100 * tr;
                    float c10 = c010 * (1.0f - tr) + c110 * tr;
                    float c01 = c001 * (1.0f - tr) + c101 * tr;
                    float c11 = c011 * (1.0f - tr) + c111 * tr;

                    float c0 = c00 * (1.0f - tg) + c10 * tg;
                    float c1 = c01 * (1.0f - tg) + c11 * tg;

                    out.rgba32f[dstIdx + c] = std::clamp(c0 * (1.0f - tb) + c1 * tb, 0.0f, 1.0f);
                }
                out.rgba32f[dstIdx + 3] = 1.0f;
            }
        }
    }
    return out;
}

bool ClutLibrary::loadCubeFile(const fs::path& path, ClutTable3D& outTable, std::string& outError) {
    std::ifstream ifs(path, std::ios::binary);
    if (!ifs) {
        outError = "Cannot open .cube file";
        return false;
    }

    int lutSize = 0;
    std::array<float, 3> domMin = {0.0f, 0.0f, 0.0f};
    std::array<float, 3> domMax = {1.0f, 1.0f, 1.0f};
    std::vector<float> rgb;

    // Raw byte line reader strips UTF-8 BOM and inline `#` comments, preserving GBK/Latin-1 comment resilience.
    std::string line;
    while (std::getline(ifs, line)) {
        stripUtf8Bom(line);
        if (!line.empty() && line.back() == '\r') line.pop_back();
        if (auto hashPos = line.find('#'); hashPos != std::string::npos) line.resize(hashPos);
        size_t first = line.find_first_not_of(" \t");
        if (first == std::string::npos) continue;

        std::istringstream iss(line.substr(first));
        std::string tok;
        iss >> tok;
        if (tok.empty()) continue;

        std::string upper = tok;
        for (auto& ch : upper) ch = static_cast<char>(std::toupper(static_cast<unsigned char>(ch)));

        if (upper == "TITLE" || upper == "LUT_1D_SIZE") {
            continue;
        } else if (upper == "LUT_3D_SIZE") {
            iss >> lutSize;
            if (lutSize <= 1 || lutSize > 256) {
                outError = "Unsupported LUT_3D_SIZE";
                return false;
            }
            rgb.reserve(static_cast<size_t>(lutSize) * lutSize * lutSize * 3ULL);
        } else if (upper == "DOMAIN_MIN") {
            iss >> domMin[0] >> domMin[1] >> domMin[2];
        } else if (upper == "DOMAIN_MAX") {
            iss >> domMax[0] >> domMax[1] >> domMax[2];
        } else {
            char* end1 = nullptr;
            float r = std::strtof(tok.c_str(), &end1);
            if (end1 == tok.c_str()) continue;
            float g = 0.0f, b = 0.0f;
            if (!(iss >> g >> b)) continue;
            rgb.push_back(r);
            rgb.push_back(g);
            rgb.push_back(b);
        }
    }

    if (lutSize <= 1 || rgb.size() < static_cast<size_t>(lutSize) * lutSize * lutSize * 3ULL) {
        outError = "Incomplete .cube 3D LUT table";
        return false;
    }

    outTable = resampleTo64(rgb, lutSize, domMin, domMax);
    return true;
}

bool ClutLibrary::loadHaldImageFile(const fs::path& path, ClutTable3D& outTable, std::string& outError) {
    std::ifstream ifs(path, std::ios::binary | std::ios::ate);
    if (!ifs) {
        outError = "Cannot open HALD image";
        return false;
    }
    auto sz = ifs.tellg();
    if (sz <= 0 || sz > (256LL * 1024 * 1024)) {
        outError = "Invalid or empty HALD image size";
        return false;
    }
    std::vector<uint8_t> rawBytes(static_cast<size_t>(sz));
    ifs.seekg(0);
    if (!ifs.read(reinterpret_cast<char*>(rawBytes.data()), sz)) {
        outError = "Failed reading HALD image";
        return false;
    }

    cv::Mat img = cv::imdecode(rawBytes, cv::IMREAD_UNCHANGED | cv::IMREAD_ANYDEPTH | cv::IMREAD_ANYCOLOR);
    if (img.empty() || img.cols != img.rows || img.channels() < 3) {
        outError = "HALD image must be square with at least 3 channels";
        return false;
    }

    int s = img.cols;
    long long pixels = static_cast<long long>(s) * s;
    int n = static_cast<int>(std::llround(std::cbrt(static_cast<double>(pixels))));
    if (n <= 1 || static_cast<long long>(n) * n * n != pixels) {
        outError = "HALD dimension S*S does not equal N^3";
        return false;
    }

    double invMax = (img.depth() == CV_16U) ? (1.0 / 65535.0) : (img.depth() == CV_32F) ? 1.0 : (1.0 / 255.0);
    std::vector<float> rgb(static_cast<size_t>(pixels) * 3ULL);
    const int ch = img.channels();

    for (int y = 0; y < s; ++y) {
        for (int x = 0; x < s; ++x) {
            size_t idx = (static_cast<size_t>(y) * s + x) * 3ULL;
            if (img.depth() == CV_16U) {
                const uint16_t* p = img.ptr<uint16_t>(y) + x * ch;
                rgb[idx + 0] = static_cast<float>(p[2] * invMax);
                rgb[idx + 1] = static_cast<float>(p[1] * invMax);
                rgb[idx + 2] = static_cast<float>(p[0] * invMax);
            } else if (img.depth() == CV_32F) {
                const float* p = img.ptr<float>(y) + x * ch;
                rgb[idx + 0] = std::clamp(p[2], 0.0f, 1.0f);
                rgb[idx + 1] = std::clamp(p[1], 0.0f, 1.0f);
                rgb[idx + 2] = std::clamp(p[0], 0.0f, 1.0f);
            } else {
                const uint8_t* p = img.ptr<uint8_t>(y) + x * ch;
                rgb[idx + 0] = static_cast<float>(p[2] * invMax);
                rgb[idx + 1] = static_cast<float>(p[1] * invMax);
                rgb[idx + 2] = static_cast<float>(p[0] * invMax);
            }
        }
    }

    outTable = resampleTo64(rgb, n);
    return true;
}

ID3D11ShaderResourceView* ClutLibrary::getOrUploadTexture3D(gpu::D3D11Context& gpu, const std::string& name) {
    if (name.empty() || !gpu.device()) return nullptr;
    std::lock_guard<std::mutex> lk(mutex_);
    ensureScanned();

    auto it = entries_.find(name);
    if (it == entries_.end()) return nullptr;
    Entry& entry = it->second;
    if (entry.loadFailed) return nullptr;

    const std::string pathKey = utf8FromPath(entry.path);
    for (auto lruIt = gpuLru_.begin(); lruIt != gpuLru_.end(); ++lruIt) {
        if (lruIt->first == pathKey) {
            gpuLru_.splice(gpuLru_.begin(), gpuLru_, lruIt);
            return lruIt->second.srv.Get();
        }
    }

    ClutTable3D table;
    std::string err;
    auto ext = toLower(entry.path.extension().string());
    bool loaded = (ext == ".cube")
        ? loadCubeFile(entry.path, table, err)
        : loadHaldImageFile(entry.path, table, err);
    if (!loaded) {
        entry.loadFailed = true;
        return nullptr;
    }

    D3D11_TEXTURE3D_DESC desc{};
    desc.Width = 64;
    desc.Height = 64;
    desc.Depth = 64;
    desc.MipLevels = 1;
    desc.Format = DXGI_FORMAT_R32G32B32A32_FLOAT;
    desc.Usage = D3D11_USAGE_IMMUTABLE;
    desc.BindFlags = D3D11_BIND_SHADER_RESOURCE;

    D3D11_SUBRESOURCE_DATA initData{};
    initData.pSysMem = table.rgba32f.data();
    initData.SysMemPitch = 64 * 4 * sizeof(float);
    initData.SysMemSlicePitch = 64 * 64 * 4 * sizeof(float);

    GpuCubeEntry cube;
    if (FAILED(gpu.device()->CreateTexture3D(&desc, &initData, &cube.tex3d))) {
        entry.loadFailed = true;
        return nullptr;
    }

    D3D11_SHADER_RESOURCE_VIEW_DESC srvDesc{};
    srvDesc.Format = desc.Format;
    srvDesc.ViewDimension = D3D11_SRV_DIMENSION_TEXTURE3D;
    srvDesc.Texture3D.MipLevels = 1;
    srvDesc.Texture3D.MostDetailedMip = 0;

    if (FAILED(gpu.device()->CreateShaderResourceView(cube.tex3d.Get(), &srvDesc, &cube.srv))) {
        entry.loadFailed = true;
        return nullptr;
    }

    ID3D11ShaderResourceView* ret = cube.srv.Get();
    gpuLru_.emplace_front(pathKey, std::move(cube));
    while (gpuLru_.size() > kMaxGpuCluts) gpuLru_.pop_back();
    return ret;
}

} // namespace phos::core
