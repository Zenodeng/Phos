#include "core/dcp_profile_engine.h"
#include <nlohmann/json.hpp>
#include <algorithm>
#include <cmath>
#include <cstring>
#include <fstream>

namespace fs = std::filesystem;

namespace phos::core {

namespace {

inline double toPerc(double v) {
    double c = std::clamp(v, 0.0, 1.0);
    return c <= 0.0031308 ? c * 12.92 : 1.055 * std::pow(c, 1.0 / 2.4) - 0.055;
}

inline double toLin(double v) {
    double c = std::clamp(v, 0.0, 1.0);
    return c <= 0.04045 ? c / 12.92 : std::pow((c + 0.055) / 1.055, 2.4);
}

inline double hueWeight(double h, double center, double width) {
    double d = std::abs(h - center);
    if (d > 180.0) d = 360.0 - d;
    return std::max(0.0, 1.0 - d / width);
}

std::array<double, 3> rgbToHSV(double r, double g, double b) {
    double mx = std::max({r, g, b});
    double mn = std::min({r, g, b});
    double d = mx - mn;
    double s = mx > 1e-6 ? d / mx : 0.0;
    double h = 0.0;
    if (d > 1e-6) {
        if (mx == r) h = std::fmod((g - b) / d, 6.0);
        else if (mx == g) h = (b - r) / d + 2.0;
        else h = (r - g) / d + 4.0;
        h *= 60.0;
        if (h < 0.0) h += 360.0;
    }
    return {h, s, mx};
}

std::array<double, 3> hsvToRGB(double h, double s, double v) {
    if (s <= 1e-6) return {v, v, v};
    double hh = std::fmod(std::fmod(h, 360.0) + 360.0, 360.0) / 60.0;
    int i = static_cast<int>(std::floor(hh)) % 6;
    double f = hh - std::floor(hh);
    double p = v * (1.0 - s);
    double q = v * (1.0 - s * f);
    double t = v * (1.0 - s * (1.0 - f));
    switch (i) {
        case 0: return {v, t, p};
        case 1: return {q, v, p};
        case 2: return {p, v, t};
        case 3: return {p, q, v};
        case 4: return {t, p, v};
        default: return {v, p, q};
    }
}

double illuminantKelvin(int code) {
    switch (code) {
        case 17: return 2856.0;
        case 18: return 4874.0;
        case 19: return 6774.0;
        case 20: return 5503.0;
        case 21: return 6504.0;
        case 22: return 7504.0;
        case 23: return 5003.0;
        default: return 5500.0;
    }
}

using Mat3 = std::array<double, 9>;

Mat3 mul3(const Mat3& a, const Mat3& b) {
    Mat3 o{};
    for (int r = 0; r < 3; ++r) {
        for (int c = 0; c < 3; ++c) {
            o[r * 3 + c] = a[r * 3 + 0] * b[0 * 3 + c]
                         + a[r * 3 + 1] * b[1 * 3 + c]
                         + a[r * 3 + 2] * b[2 * 3 + c];
        }
    }
    return o;
}

std::array<double, 3> mulVec(const Mat3& m, const std::array<double, 3>& v) {
    return {
        m[0] * v[0] + m[1] * v[1] + m[2] * v[2],
        m[3] * v[0] + m[4] * v[1] + m[5] * v[2],
        m[6] * v[0] + m[7] * v[1] + m[8] * v[2]
    };
}

Mat3 normalizeRowsForWhite(const Mat3& m) {
    auto w = mulVec(m, {1.0, 1.0, 1.0});
    Mat3 s{
        std::abs(w[0]) > 1e-5 ? 1.0 / w[0] : 1.0, 0.0, 0.0,
        0.0, std::abs(w[1]) > 1e-5 ? 1.0 / w[1] : 1.0, 0.0,
        0.0, 0.0, std::abs(w[2]) > 1e-5 ? 1.0 / w[2] : 1.0
    };
    return mul3(s, m);
}

std::optional<Mat3> invertMat3(const Mat3& m) {
    double det = m[0] * (m[4] * m[8] - m[5] * m[7])
               - m[1] * (m[3] * m[8] - m[5] * m[6])
               + m[2] * (m[3] * m[7] - m[4] * m[6]);
    if (std::abs(det) <= 1e-8) return std::nullopt;
    double inv = 1.0 / det;
    return Mat3{
        (m[4] * m[8] - m[5] * m[7]) * inv, (m[2] * m[7] - m[1] * m[8]) * inv, (m[1] * m[5] - m[2] * m[4]) * inv,
        (m[5] * m[6] - m[3] * m[8]) * inv, (m[0] * m[8] - m[2] * m[6]) * inv, (m[2] * m[3] - m[0] * m[5]) * inv,
        (m[3] * m[7] - m[4] * m[6]) * inv, (m[1] * m[6] - m[0] * m[7]) * inv, (m[0] * m[4] - m[1] * m[3]) * inv
    };
}

std::optional<Mat3> buildCameraToLinearSRGB(const DcpProfile& dcp, double t) {
    static constexpr Mat3 kXyzD50ToSRGB = {
         3.1338561, -1.6168667, -0.4906146,
        -0.9787684,  1.9161415,  0.0334540,
         0.0719453, -0.2289914,  1.4052427
    };
    auto lerpMat = [&](const std::vector<double>& m1, const std::vector<double>& m2) -> Mat3 {
        Mat3 r{};
        if (m2.size() == 9) {
            for (int i = 0; i < 9; ++i) r[i] = m1[i] * (1.0 - t) + m2[i] * t;
        } else {
            for (int i = 0; i < 9; ++i) r[i] = m1[i];
        }
        return r;
    };
    if (dcp.forwardMatrix1.size() == 9) {
        Mat3 fm = lerpMat(dcp.forwardMatrix1, dcp.forwardMatrix2);
        return normalizeRowsForWhite(mul3(kXyzD50ToSRGB, fm));
    }
    if (dcp.colorMatrix1.size() == 9) {
        Mat3 cm = lerpMat(dcp.colorMatrix1, dcp.colorMatrix2);
        auto inv = invertMat3(cm);
        if (!inv) return std::nullopt;
        return normalizeRowsForWhite(mul3(kXyzD50ToSRGB, *inv));
    }
    return std::nullopt;
}

std::array<double, 3> sampleHSVMap(double h, double s, double v,
                                   const std::vector<int>& dims, const std::vector<float>& table) {
    if (dims.size() < 3) return {0.0, 1.0, 1.0};
    const int hDivs = dims[0], sDivs = dims[1], vDivs = dims[2];
    if (hDivs < 2 || sDivs < 2 || vDivs < 1 ||
        table.size() < static_cast<size_t>(hDivs) * sDivs * vDivs * 3ULL) {
        return {0.0, 1.0, 1.0};
    }

    double hPos = (h / 360.0) * hDivs;
    int h0 = ((static_cast<int>(std::floor(hPos)) % hDivs) + hDivs) % hDivs;
    int h1 = (h0 + 1) % hDivs;
    double fh = hPos - std::floor(hPos);

    double sPos = std::clamp(s, 0.0, 1.0) * (sDivs - 1);
    int s0 = std::min(static_cast<int>(std::floor(sPos)), sDivs - 1);
    int s1 = std::min(s0 + 1, sDivs - 1);
    double fs = sPos - s0;

    double vPos = vDivs > 1 ? std::clamp(v, 0.0, 1.0) * (vDivs - 1) : 0.0;
    int v0 = std::min(static_cast<int>(std::floor(vPos)), vDivs - 1);
    int v1 = std::min(v0 + 1, vDivs - 1);
    double fv = vPos - v0;

    auto entry = [&](int vi, int hi, int si) -> std::array<double, 3> {
        size_t idx = (static_cast<size_t>(vi * hDivs + hi) * sDivs + si) * 3ULL;
        return {table[idx], table[idx + 1], table[idx + 2]};
    };
    auto lerp3 = [](const std::array<double, 3>& a, const std::array<double, 3>& b, double t) -> std::array<double, 3> {
        return {a[0] + (b[0] - a[0]) * t, a[1] + (b[1] - a[1]) * t, a[2] + (b[2] - a[2]) * t};
    };

    auto c00 = lerp3(entry(v0, h0, s0), entry(v0, h0, s1), fs);
    auto c01 = lerp3(entry(v0, h1, s0), entry(v0, h1, s1), fs);
    auto c10 = lerp3(entry(v1, h0, s0), entry(v1, h0, s1), fs);
    auto c11 = lerp3(entry(v1, h1, s0), entry(v1, h1, s1), fs);
    auto c0 = lerp3(c00, c01, fh);
    auto c1 = lerp3(c10, c11, fh);
    return lerp3(c0, c1, fv);
}

std::vector<double> buildToneCurveLUT(std::vector<DcpCurvePoint> pts, int size = 256) {
    std::sort(pts.begin(), pts.end(), [](const DcpCurvePoint& a, const DcpCurvePoint& b) { return a.x < b.x; });
    std::vector<double> lut(size, 0.0);
    for (int i = 0; i < size; ++i) {
        double x = static_cast<double>(i) / (size - 1);
        if (x <= pts.front().x) { lut[i] = pts.front().y; continue; }
        if (x >= pts.back().x)  { lut[i] = pts.back().y; continue; }
        size_t hi = 1;
        while (hi < pts.size() && pts[hi].x < x) ++hi;
        size_t lo = hi - 1;
        double dx = std::max(pts[hi].x - pts[lo].x, 1e-6);
        double t = (x - pts[lo].x) / dx;
        lut[i] = std::clamp(pts[lo].y + (pts[hi].y - pts[lo].y) * t, 0.0, 1.0);
    }
    return lut;
}

double sampleLUT(const std::vector<double>& lut, double x) {
    double pos = std::clamp(x, 0.0, 1.0) * static_cast<double>(lut.size() - 1);
    size_t i0 = static_cast<size_t>(std::floor(pos));
    size_t i1 = std::min(i0 + 1, lut.size() - 1);
    double f = pos - static_cast<double>(i0);
    return lut[i0] + (lut[i1] - lut[i0]) * f;
}

std::string pathToUtf8(const fs::path& p) {
    auto u8 = p.u8string();
    return std::string(reinterpret_cast<const char*>(u8.data()), u8.size());
}

} // namespace

void DcpProfileEngine::setProfilesDirectory(const fs::path& dir) {
    std::lock_guard<std::mutex> lk(mutex_);
    profilesDir_ = dir;
    parsedCache_.clear();
    gpuCubeLru_.clear();
}

void DcpProfileEngine::clearCache() {
    std::lock_guard<std::mutex> lk(mutex_);
    gpuCubeLru_.clear();
}

bool DcpProfileEngine::parseDcpBytes(const uint8_t* data, size_t size, const std::string& id,
                                     DcpProfile& outProfile, std::string& outError) {
    if (!data || size < 16) {
        outError = "Invalid DCP header";
        return false;
    }
    bool littleEndian = false;
    if (data[0] == 0x49 && data[1] == 0x49) littleEndian = true;
    else if (data[0] == 0x4D && data[1] == 0x4D) littleEndian = false;
    else {
        outError = "Invalid DCP byte order marker";
        return false;
    }

    auto u16 = [&](size_t off) -> uint16_t {
        if (off + 2 > size) return 0;
        return littleEndian
            ? static_cast<uint16_t>(data[off] | (static_cast<uint16_t>(data[off + 1]) << 8))
            : static_cast<uint16_t>((static_cast<uint16_t>(data[off]) << 8) | data[off + 1]);
    };
    auto u32 = [&](size_t off) -> uint32_t {
        if (off + 4 > size) return 0;
        return littleEndian
            ? (uint32_t(data[off]) | (uint32_t(data[off + 1]) << 8) | (uint32_t(data[off + 2]) << 16) | (uint32_t(data[off + 3]) << 24))
            : ((uint32_t(data[off]) << 24) | (uint32_t(data[off + 1]) << 16) | (uint32_t(data[off + 2]) << 8) | uint32_t(data[off + 3]));
    };
    auto i32 = [&](size_t off) -> int32_t {
        uint32_t v = u32(off);
        int32_t r = 0;
        std::memcpy(&r, &v, sizeof(r));
        return r;
    };
    auto f32 = [&](size_t off) -> float {
        uint32_t v = u32(off);
        float r = 0.0f;
        std::memcpy(&r, &v, sizeof(r));
        return r;
    };

    const uint16_t magic = u16(2);
    if (magic != 0x4352 && magic != 42) {
        outError = "Not a standard Adobe DCP profile";
        return false;
    }
    const size_t ifdOffset = static_cast<size_t>(u32(4));
    if (ifdOffset < 8 || ifdOffset + 2 > size) {
        outError = "DCP IFD offset out of bounds";
        return false;
    }

    const size_t entryCount = static_cast<size_t>(u16(ifdOffset));
    DcpProfile prof;
    prof.id = id;
    prof.name = fs::path(reinterpret_cast<const char8_t*>(id.c_str())).stem().string();
    prof.isBuiltin = false;

    auto typeSize = [](uint16_t t) -> size_t {
        switch (t) {
            case 1: case 2: case 6: case 7: return 1;
            case 3: case 8: return 2;
            case 4: case 9: case 11: return 4;
            case 5: case 10: case 12: return 8;
            default: return 1;
        }
    };
    auto readSRationalArray = [&](size_t off, size_t cnt) -> std::vector<double> {
        if (cnt > 1024 || off + cnt * 8 > size) return {};
        std::vector<double> out;
        out.reserve(cnt);
        for (size_t k = 0; k < cnt; ++k) {
            double num = static_cast<double>(i32(off + k * 8));
            double den = static_cast<double>(i32(off + k * 8 + 4));
            out.push_back(std::abs(den) > 1e-12 ? (num / den) : 0.0);
        }
        return out;
    };
    auto readFloatArray = [&](size_t off, size_t cnt) -> std::vector<float> {
        if (cnt > 4000000 || off + cnt * 4 > size) return {};
        std::vector<float> out;
        out.reserve(cnt);
        for (size_t k = 0; k < cnt; ++k) out.push_back(f32(off + k * 4));
        return out;
    };
    auto readUInt32Array = [&](size_t off, size_t cnt) -> std::vector<int> {
        if (cnt > 64 || off + cnt * 4 > size) return {};
        std::vector<int> out;
        out.reserve(cnt);
        for (size_t k = 0; k < cnt; ++k) out.push_back(static_cast<int>(u32(off + k * 4)));
        return out;
    };
    auto readAscii = [&](size_t off, size_t cnt) -> std::string {
        if (cnt == 0 || cnt > 1024 || off + cnt > size) return {};
        size_t len = 0;
        while (len < cnt && data[off + len] != 0) ++len;
        std::string s(reinterpret_cast<const char*>(data + off), len);
        while (!s.empty() && std::isspace(static_cast<unsigned char>(s.back()))) s.pop_back();
        size_t start = 0;
        while (start < s.size() && std::isspace(static_cast<unsigned char>(s[start]))) ++start;
        return s.substr(start);
    };

    const size_t maxEntries = std::min<size_t>(entryCount, 256);
    for (size_t i = 0; i < maxEntries; ++i) {
        size_t eOff = ifdOffset + 2 + i * 12;
        if (eOff + 12 > size) break;
        uint16_t tag = u16(eOff);
        uint16_t typ = u16(eOff + 2);
        size_t cnt = static_cast<size_t>(u32(eOff + 4));
        size_t totalBytes = cnt * typeSize(typ);
        size_t valOff = (totalBytes <= 4) ? (eOff + 8) : static_cast<size_t>(u32(eOff + 8));
        if (valOff + std::min<size_t>(totalBytes, 4) > size) continue;

        switch (tag) {
            case 50721: prof.colorMatrix1 = readSRationalArray(valOff, cnt); break;
            case 50722: prof.colorMatrix2 = readSRationalArray(valOff, cnt); break;
            case 50778: prof.illuminant1 = static_cast<int>(typ == 3 ? u16(valOff) : std::min<uint32_t>(u32(valOff), 65535u)); break;
            case 50779: prof.illuminant2 = static_cast<int>(typ == 3 ? u16(valOff) : std::min<uint32_t>(u32(valOff), 65535u)); break;
            case 50931: prof.cameraRestriction = readAscii(valOff, cnt); break;
            case 50936: {
                auto s = readAscii(valOff, cnt);
                if (!s.empty()) prof.name = s;
                break;
            }
            case 50937: prof.hueSatDims = readUInt32Array(valOff, cnt); break;
            case 50938: prof.hueSatData1 = readFloatArray(valOff, cnt); break;
            case 50939: prof.hueSatData2 = readFloatArray(valOff, cnt); break;
            case 50940: {
                auto raw = readFloatArray(valOff, cnt);
                prof.toneCurve.clear();
                for (size_t k = 0; k + 1 < raw.size(); k += 2) {
                    prof.toneCurve.push_back({static_cast<double>(raw[k]), static_cast<double>(raw[k + 1])});
                }
                break;
            }
            case 50964: prof.forwardMatrix1 = readSRationalArray(valOff, cnt); break;
            case 50965: prof.forwardMatrix2 = readSRationalArray(valOff, cnt); break;
            case 50981: prof.lookTableDims = readUInt32Array(valOff, cnt); break;
            case 50982: prof.lookTableData = readFloatArray(valOff, cnt); break;
            default: break;
        }
    }

    if (!prof.hasColorLook()) {
        outError = "DCP file contains no valid color matrix, LookTable, or tone curve";
        return false;
    }
    outProfile = std::move(prof);
    return true;
}

std::optional<DcpProfile> DcpProfileEngine::loadProfile(const std::string& id) {
    if (id.empty() || id == kFlatBuiltinId || id == kVividBuiltinId || id == kPortraitBuiltinId) return std::nullopt;
    {
        std::lock_guard<std::mutex> lk(mutex_);
        if (auto it = parsedCache_.find(id); it != parsedCache_.end()) return it->second;
    }
    if (profilesDir_.empty()) return std::nullopt;
    fs::path p = profilesDir_ / fs::path(reinterpret_cast<const char8_t*>(id.c_str()));
    std::ifstream ifs(p, std::ios::binary | std::ios::ate);
    if (!ifs) return std::nullopt;
    auto sz = ifs.tellg();
    if (sz <= 0 || sz > 32LL * 1024 * 1024) return std::nullopt;
    std::vector<uint8_t> bytes(static_cast<size_t>(sz));
    ifs.seekg(0);
    if (!ifs.read(reinterpret_cast<char*>(bytes.data()), sz)) return std::nullopt;

    DcpProfile prof;
    std::string err;
    if (!parseDcpBytes(bytes.data(), bytes.size(), id, prof, err)) return std::nullopt;

    std::lock_guard<std::mutex> lk(mutex_);
    parsedCache_[id] = prof;
    return prof;
}

bool DcpProfileEngine::importDcpFile(const fs::path& sourcePath, std::string& outProfileId, std::string& outError) {
    std::ifstream ifs(sourcePath, std::ios::binary | std::ios::ate);
    if (!ifs) {
        outError = "Cannot open .dcp file";
        return false;
    }
    auto sz = ifs.tellg();
    if (sz <= 0 || sz > 32LL * 1024 * 1024) {
        outError = "DCP file exceeds 32 MB limit or is empty";
        return false;
    }
    std::vector<uint8_t> bytes(static_cast<size_t>(sz));
    ifs.seekg(0);
    if (!ifs.read(reinterpret_cast<char*>(bytes.data()), sz)) {
        outError = "Failed reading .dcp file";
        return false;
    }

    const std::string fileName = pathToUtf8(sourcePath.filename());
    DcpProfile parsed;
    if (!parseDcpBytes(bytes.data(), bytes.size(), fileName, parsed, outError)) {
        return false;
    }

    std::error_code ec;
    fs::create_directories(profilesDir_, ec);
    const fs::path dest = profilesDir_ / sourcePath.filename();
    std::ofstream ofs(dest, std::ios::binary | std::ios::trunc);
    if (!ofs || !ofs.write(reinterpret_cast<const char*>(bytes.data()), static_cast<std::streamsize>(bytes.size()))) {
        outError = "Failed writing .dcp file into CameraProfiles directory";
        return false;
    }
    ofs.close();

    {
        std::lock_guard<std::mutex> lk(mutex_);
        parsedCache_[fileName] = std::move(parsed);
        gpuCubeLru_.clear();
    }
    outProfileId = fileName;
    return true;
}

std::string DcpProfileEngine::listProfilesJson() {
    nlohmann::json arr = nlohmann::json::array();
    arr.push_back({{"id", ""}, {"name", "默认（标准）"}, {"subtitle", "原始解码输出"}, {"isDCP", false}});
    arr.push_back({{"id", kFlatBuiltinId}, {"name", "中性线性（Flat）"}, {"subtitle", "压平反差保留最大动态范围"}, {"isDCP", false}});
    arr.push_back({{"id", kVividBuiltinId}, {"name", "鲜艳风光（Vivid）"}, {"subtitle", "加深蓝天绿叶与微反差"}, {"isDCP", false}});
    arr.push_back({{"id", kPortraitBuiltinId}, {"name", "人像柔和（Portrait）"}, {"subtitle", "柔化肤色红黄过渡与高光滚降"}, {"isDCP", false}});

    std::error_code ec;
    if (!profilesDir_.empty() && fs::exists(profilesDir_, ec)) {
        std::vector<fs::path> files;
        for (const auto& e : fs::directory_iterator(profilesDir_, ec)) {
            if (!e.is_regular_file(ec)) continue;
            auto ext = e.path().extension().string();
            for (auto& ch : ext) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
            if (ext == ".dcp") files.push_back(e.path());
        }
        std::sort(files.begin(), files.end());
        for (const auto& f : files) {
            std::string id = pathToUtf8(f.filename());
            if (auto prof = loadProfile(id)) {
                arr.push_back({
                    {"id", id},
                    {"name", prof->name},
                    {"subtitle", prof->cameraRestriction.empty() ? "Adobe DCP" : prof->cameraRestriction},
                    {"isDCP", true}
                });
            }
        }
    }
    return arr.dump();
}

void DcpProfileEngine::buildBuiltinCube(int kind, double amount, std::vector<float>& out) {
    constexpr int D = kCubeDim;
    const double last = static_cast<double>(D - 1);
    const double k = std::clamp(amount, 0.0, 2.0);
    out.assign(static_cast<size_t>(D) * D * D * 4ULL, 0.0f);

    for (int bi = 0; bi < D; ++bi) {
        for (int gi = 0; gi < D; ++gi) {
            for (int ri = 0; ri < D; ++ri) {
                double r0 = ri / last, g0 = gi / last, b0 = bi / last;
                auto [h, s, v] = rgbToHSV(toPerc(r0), toPerc(g0), toPerc(b0));
                if (kind == 0) { // flat
                    v = 0.04 + 0.90 * std::pow(v, 0.90);
                    s *= 0.88;
                } else if (kind == 1) { // vivid
                    v = v < 0.5 ? 0.5 * std::pow(2.0 * v, 1.14) : 1.0 - 0.5 * std::pow(2.0 * (1.0 - v), 1.14);
                    double blueW = hueWeight(h, 215.0, 45.0);
                    double greenW = hueWeight(h, 120.0, 45.0);
                    s = std::min(1.0, s * (1.12 + 0.14 * blueW + 0.10 * greenW));
                    v = std::clamp(v - 0.04 * blueW * s, 0.0, 1.0);
                } else { // portrait
                    double skinW = hueWeight(h, 26.0, 28.0);
                    h = std::fmod(h + 2.5 * skinW, 360.0);
                    s *= (0.95 - 0.10 * skinW);
                    v = v > 0.72 ? 0.72 + (v - 0.72) * 0.92 : v * 1.03;
                    v = std::clamp(v, 0.0, 1.0);
                }
                auto [pr, pg, pb] = hsvToRGB(h, std::clamp(s, 0.0, 1.0), std::clamp(v, 0.0, 1.0));
                double rl = toLin(pr), gl = toLin(pg), bl = toLin(pb);
                size_t o = (static_cast<size_t>(bi) * D * D + static_cast<size_t>(gi) * D + ri) * 4ULL;
                out[o + 0] = static_cast<float>(std::max(0.0, r0 + (rl - r0) * k));
                out[o + 1] = static_cast<float>(std::max(0.0, g0 + (gl - g0) * k));
                out[o + 2] = static_cast<float>(std::max(0.0, b0 + (bl - b0) * k));
                out[o + 3] = 1.0f;
            }
        }
    }
}

void DcpProfileEngine::buildDcpCube(const DcpProfile& dcp, double amount, double kelvin,
                                    bool inputIsCameraRGB, std::vector<float>& out) {
    constexpr int D = kCubeDim;
    const double last = static_cast<double>(D - 1);
    const double k = std::clamp(amount, 0.0, 2.0);
    const double t1 = illuminantKelvin(dcp.illuminant1);
    const double t2 = illuminantKelvin(dcp.illuminant2);
    const double invT = 1.0 / std::max(kelvin, 1500.0);
    const double inv1 = 1.0 / t1, inv2 = 1.0 / t2;
    const double interp = std::abs(inv2 - inv1) > 1e-6 ? std::clamp((invT - inv1) / (inv2 - inv1), 0.0, 1.0) : 0.0;

    auto camToSRGB = inputIsCameraRGB ? buildCameraToLinearSRGB(dcp, interp) : std::nullopt;
    std::vector<double> curveLUT;
    if (dcp.toneCurve.size() >= 2) curveLUT = buildToneCurveLUT(dcp.toneCurve, 256);

    const bool hasHS = dcp.hueSatDims.size() == 3 && !dcp.hueSatData1.empty();
    std::vector<float> mergedHS;
    if (hasHS) {
        if (dcp.hueSatData2.size() == dcp.hueSatData1.size() && interp > 1e-4) {
            mergedHS.resize(dcp.hueSatData1.size());
            float w2 = static_cast<float>(interp), w1 = 1.0f - w2;
            for (size_t i = 0; i < mergedHS.size(); ++i) {
                mergedHS[i] = dcp.hueSatData1[i] * w1 + dcp.hueSatData2[i] * w2;
            }
        } else {
            mergedHS = dcp.hueSatData1;
        }
    }
    const bool hasLook = dcp.lookTableDims.size() == 3 && !dcp.lookTableData.empty();

    out.assign(static_cast<size_t>(D) * D * D * 4ULL, 0.0f);
    for (int bi = 0; bi < D; ++bi) {
        for (int gi = 0; gi < D; ++gi) {
            for (int ri = 0; ri < D; ++ri) {
                double r0 = ri / last, g0 = gi / last, b0 = bi / last;
                double r = r0, g = g0, b = b0;

                if (camToSRGB) {
                    auto v = mulVec(*camToSRGB, {r, g, b});
                    r = std::clamp(v[0], 0.0, 1.0);
                    g = std::clamp(v[1], 0.0, 1.0);
                    b = std::clamp(v[2], 0.0, 1.0);
                }
                if (hasHS) {
                    auto [h, s, v] = rgbToHSV(r, g, b);
                    auto [dh, sm, vm] = sampleHSVMap(h, s, v, dcp.hueSatDims, mergedHS);
                    h = std::fmod(std::fmod(h + dh, 360.0) + 360.0, 360.0);
                    s = std::clamp(s * sm, 0.0, 1.0);
                    v = std::clamp(v * vm, 0.0, 1.0);
                    auto rgb = hsvToRGB(h, s, v);
                    r = rgb[0]; g = rgb[1]; b = rgb[2];
                }
                if (hasLook) {
                    auto [h, s, v] = rgbToHSV(r, g, b);
                    auto [dh, sm, vm] = sampleHSVMap(h, s, v, dcp.lookTableDims, dcp.lookTableData);
                    h = std::fmod(std::fmod(h + dh, 360.0) + 360.0, 360.0);
                    s = std::clamp(s * sm, 0.0, 1.0);
                    v = std::clamp(v * vm, 0.0, 1.0);
                    auto rgb = hsvToRGB(h, s, v);
                    r = rgb[0]; g = rgb[1]; b = rgb[2];
                }
                if (!curveLUT.empty()) {
                    r = toLin(sampleLUT(curveLUT, toPerc(r)));
                    g = toLin(sampleLUT(curveLUT, toPerc(g)));
                    b = toLin(sampleLUT(curveLUT, toPerc(b)));
                }

                double rf = inputIsCameraRGB ? r : std::max(0.0, r0 + (r - r0) * k);
                double gf = inputIsCameraRGB ? g : std::max(0.0, g0 + (g - g0) * k);
                double bf = inputIsCameraRGB ? b : std::max(0.0, b0 + (b - b0) * k);
                size_t o = (static_cast<size_t>(bi) * D * D + static_cast<size_t>(gi) * D + ri) * 4ULL;
                out[o + 0] = static_cast<float>(rf);
                out[o + 1] = static_cast<float>(gf);
                out[o + 2] = static_cast<float>(bf);
                out[o + 3] = 1.0f;
            }
        }
    }
}

bool DcpProfileEngine::buildCubeRgba32f(const std::string& profileId, double amount, double temperatureKelvin,
                                        bool inputIsCameraRGB, std::vector<float>& outRgba32f) {
    if (profileId.empty() || amount <= 0.001) return false;
    if (profileId == kFlatBuiltinId) {
        buildBuiltinCube(0, amount, outRgba32f);
        return true;
    }
    if (profileId == kVividBuiltinId) {
        buildBuiltinCube(1, amount, outRgba32f);
        return true;
    }
    if (profileId == kPortraitBuiltinId) {
        buildBuiltinCube(2, amount, outRgba32f);
        return true;
    }
    auto dcp = loadProfile(profileId);
    if (!dcp) return false;
    buildDcpCube(*dcp, amount, temperatureKelvin, inputIsCameraRGB, outRgba32f);
    return true;
}

ID3D11ShaderResourceView* DcpProfileEngine::getOrUploadTexture3D(gpu::D3D11Context& gpu,
                                                                 const std::string& profileId,
                                                                 double amount,
                                                                 double temperatureKelvin,
                                                                 bool inputIsCameraRGB) {
    if (profileId.empty() || amount <= 0.001) return nullptr;
    const double clampedAmount = std::clamp(amount, 0.0, 2.0);
    const int tempBucket = static_cast<int>(std::lround(temperatureKelvin / 250.0)) * 250;
    const int amtKey = static_cast<int>(std::lround(clampedAmount * 100.0));
    const std::string key = profileId + "|" + std::to_string(amtKey) + "|" + std::to_string(tempBucket) + "|" + (inputIsCameraRGB ? "1" : "0");

    {
        std::lock_guard<std::mutex> lk(mutex_);
        for (auto it = gpuCubeLru_.begin(); it != gpuCubeLru_.end(); ++it) {
            if (it->first == key) {
                gpuCubeLru_.splice(gpuCubeLru_.begin(), gpuCubeLru_, it);
                return it->second.srv.Get();
            }
        }
    }

    std::vector<float> cube;
    if (!buildCubeRgba32f(profileId, clampedAmount, static_cast<double>(tempBucket), inputIsCameraRGB, cube)) {
        return nullptr;
    }

    D3D11_TEXTURE3D_DESC td{};
    td.Width = kCubeDim;
    td.Height = kCubeDim;
    td.Depth = kCubeDim;
    td.MipLevels = 1;
    td.Format = DXGI_FORMAT_R32G32B32A32_FLOAT;
    td.Usage = D3D11_USAGE_IMMUTABLE;
    td.BindFlags = D3D11_BIND_SHADER_RESOURCE;

    D3D11_SUBRESOURCE_DATA init{};
    init.pSysMem = cube.data();
    init.SysMemPitch = kCubeDim * 4 * sizeof(float);
    init.SysMemSlicePitch = kCubeDim * kCubeDim * 4 * sizeof(float);

    GpuCubeEntry entry;
    if (FAILED(gpu.device()->CreateTexture3D(&td, &init, &entry.texture))) return nullptr;
    if (FAILED(gpu.device()->CreateShaderResourceView(entry.texture.Get(), nullptr, &entry.srv))) return nullptr;

    ID3D11ShaderResourceView* ret = entry.srv.Get();
    std::lock_guard<std::mutex> lk(mutex_);
    gpuCubeLru_.emplace_front(key, std::move(entry));
    while (gpuCubeLru_.size() > kMaxGpuCubes) gpuCubeLru_.pop_back();
    return ret;
}

} // namespace phos::core
