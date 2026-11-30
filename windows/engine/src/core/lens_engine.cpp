#include "core/lens_engine.h"
#include <nlohmann/json.hpp>
#include <algorithm>
#include <cctype>
#include <cmath>
#include <cstdlib>
#include <fstream>
#include <sstream>

namespace fs = std::filesystem;

namespace phos::core {

// Minimal zero-dependency XML DOM node for Lensfun XML databases
namespace {
struct XmlNode {
    std::string name;
    std::unordered_map<std::string, std::string> attrs;
    std::string text;
    std::vector<XmlNode> children;

    std::string attr(const std::string& key, const std::string& def = "") const {
        auto it = attrs.find(key);
        return it != attrs.end() ? it->second : def;
    }

    double attrNum(const std::string& key, double def = 0.0) const {
        auto it = attrs.find(key);
        if (it == attrs.end() || it->second.empty()) return def;
        return std::strtod(it->second.c_str(), nullptr);
    }

    const XmlNode* firstChild(const std::string& childName) const {
        for (const auto& c : children) {
            if (c.name == childName) return &c;
        }
        return nullptr;
    }

    std::string childText(const std::string& childName) const {
        if (auto* c = firstChild(childName)) return c->text;
        return {};
    }
};

std::string decodeEntities(std::string s) {
    auto rep = [&](const std::string& a, const std::string& b) {
        size_t pos = 0;
        while ((pos = s.find(a, pos)) != std::string::npos) {
            s.replace(pos, a.size(), b);
            pos += b.size();
        }
    };
    rep("&amp;", "&");
    rep("&lt;", "<");
    rep("&gt;", ">");
    rep("&quot;", "\"");
    rep("&apos;", "'");
    return s;
}

std::string trim(const std::string& s) {
    size_t a = 0;
    while (a < s.size() && std::isspace(static_cast<unsigned char>(s[a]))) ++a;
    size_t b = s.size();
    while (b > a && std::isspace(static_cast<unsigned char>(s[b - 1]))) --b;
    return s.substr(a, b - a);
}

bool parseXmlDom(const std::string& src, XmlNode& rootOut) {
    // XXE guard
    std::string lowerHead = src.substr(0, std::min<size_t>(src.size(), 4096));
    for (auto& ch : lowerHead) ch = static_cast<char>(std::tolower(static_cast<unsigned char>(ch)));
    if (lowerHead.find("<!entity") != std::string::npos || lowerHead.find("<!doctype") != std::string::npos) {
        return false;
    }

    std::vector<XmlNode> stack;
    stack.push_back(XmlNode{"__root__"});

    size_t i = 0;
    const size_t n = src.size();
    while (i < n) {
        size_t lt = src.find('<', i);
        if (lt == std::string::npos) break;
        if (lt > i && !stack.empty()) {
            std::string t = trim(decodeEntities(src.substr(i, lt - i)));
            if (!t.empty()) {
                if (!stack.back().text.empty()) stack.back().text += " ";
                stack.back().text += t;
            }
        }

        if (lt + 1 >= n) break;
        // Comment <!-- ... -->
        if (src.compare(lt, 4, "<!--") == 0) {
            size_t endC = src.find("-->", lt + 4);
            i = (endC == std::string::npos) ? n : endC + 3;
            continue;
        }
        // Processing instruction <? ... ?> or declaration
        if (src[lt + 1] == '?' || src[lt + 1] == '!') {
            size_t gt = src.find('>', lt + 2);
            i = (gt == std::string::npos) ? n : gt + 1;
            continue;
        }
        // End tag </...>
        if (src[lt + 1] == '/') {
            size_t gt = src.find('>', lt + 2);
            if (gt == std::string::npos) break;
            std::string tag = trim(src.substr(lt + 2, gt - (lt + 2)));
            if (stack.size() > 1 && stack.back().name == tag) {
                XmlNode done = std::move(stack.back());
                stack.pop_back();
                stack.back().children.push_back(std::move(done));
            }
            i = gt + 1;
            continue;
        }

        // Start tag <name attr="val" ...>
        size_t pos = lt + 1;
        while (pos < n && !std::isspace(static_cast<unsigned char>(src[pos])) && src[pos] != '>' && src[pos] != '/') ++pos;
        std::string tag = src.substr(lt + 1, pos - (lt + 1));

        XmlNode node;
        node.name = tag;
        bool selfClose = false;
        while (pos < n) {
            while (pos < n && std::isspace(static_cast<unsigned char>(src[pos]))) ++pos;
            if (pos >= n) break;
            if (src[pos] == '/' && pos + 1 < n && src[pos + 1] == '>') {
                selfClose = true;
                pos += 2;
                break;
            }
            if (src[pos] == '>') {
                ++pos;
                break;
            }
            size_t eq = pos;
            while (eq < n && src[eq] != '=' && src[eq] != '>' && !std::isspace(static_cast<unsigned char>(src[eq]))) ++eq;
            std::string key = src.substr(pos, eq - pos);
            pos = eq;
            while (pos < n && (std::isspace(static_cast<unsigned char>(src[pos])) || src[pos] == '=')) ++pos;
            std::string val;
            if (pos < n && (src[pos] == '"' || src[pos] == '\'')) {
                char q = src[pos++];
                size_t endQ = src.find(q, pos);
                if (endQ == std::string::npos) endQ = n;
                val = decodeEntities(src.substr(pos, endQ - pos));
                pos = std::min(n, endQ + 1);
            }
            if (!key.empty()) node.attrs[key] = std::move(val);
        }

        if (selfClose) {
            stack.back().children.push_back(std::move(node));
        } else {
            stack.push_back(std::move(node));
        }
        i = pos;
    }

    if (stack.empty()) return false;
    rootOut = std::move(stack.front());
    return !rootOut.children.empty();
}

std::string lowerAscii(std::string s) {
    for (auto& c : s) c = static_cast<char>(std::tolower(static_cast<unsigned char>(c)));
    return s;
}

template <typename T>
const T* nearestByFocal(const std::vector<T>& items, double focal) {
    if (items.empty()) return nullptr;
    return &(*std::min_element(items.begin(), items.end(), [focal](const T& a, const T& b) {
        return std::abs(a.focal - focal) < std::abs(b.focal - focal);
    }));
}
} // namespace

LensCorrection LensProfile::resolve(double focal, double aperture, double distance, double cameraCrop, const std::string& method) const {
    LensCorrection lc;
    lc.name = title();
    lc.profileID = id;
    lc.cameraCrop = std::max(0.25, cameraCrop);
    lc.enabled = true;
    lc.correctDistortion = true;
    lc.correctTCA = true;
    lc.correctVignetting = true;
    lc.autoCrop = true;

    // Focal-interpolated distortion
    if (!distortions.empty()) {
        std::vector<DistortionModel> sorted = distortions;
        std::sort(sorted.begin(), sorted.end(), [](const auto& a, const auto& b) { return a.focal < b.focal; });
        lc.hasDistortion = true;
        if (sorted.size() == 1 || focal <= sorted.front().focal) {
            lc.distortion = sorted.front();
        } else if (focal >= sorted.back().focal) {
            lc.distortion = sorted.back();
        } else {
            auto it = std::upper_bound(sorted.begin(), sorted.end(), focal, [](double f, const auto& d) { return f < d.focal; });
            const auto& b = *it;
            const auto& a = *(it - 1);
            if (a.model == b.model && (b.focal - a.focal) > 1e-4) {
                double t = (focal - a.focal) / (b.focal - a.focal);
                DistortionModel m = a;
                m.focal = focal;
                m.k1 = a.k1 + (b.k1 - a.k1) * t;
                m.k2 = a.k2 + (b.k2 - a.k2) * t;
                m.a = a.a + (b.a - a.a) * t;
                m.b = a.b + (b.b - a.b) * t;
                m.c = a.c + (b.c - a.c) * t;
                m.d = a.d + (b.d - a.d) * t;
                lc.distortion = m;
            } else {
                lc.distortion = (std::abs(focal - a.focal) <= std::abs(b.focal - focal)) ? a : b;
            }
        }
    }

    if (const auto* t = nearestByFocal(tcas, focal)) {
        lc.hasTCA = true;
        lc.tca = *t;
    }

    if (!vignettings.empty()) {
        lc.hasVignetting = true;
        lc.vignetting = *std::min_element(vignettings.begin(), vignettings.end(), [&](const auto& a, const auto& b) {
            double sa = std::abs(a.focal - focal) + std::abs(a.aperture - aperture) * 2.5 + std::abs(std::log(std::max(0.1, a.distance)) - std::log(std::max(0.1, distance))) * 0.5;
            double sb = std::abs(b.focal - focal) + std::abs(b.aperture - aperture) * 2.5 + std::abs(std::log(std::max(0.1, b.distance)) - std::log(std::max(0.1, distance))) * 0.5;
            return sa < sb;
        });
    }
    return lc;
}

bool LensProfileStore::parseXmlFile(const fs::path& filePath, std::vector<LensProfile>& outProfiles,
                                    std::unordered_map<std::string, double>& outCameras, std::string& outError) {
    std::ifstream ifs(filePath, std::ios::binary);
    if (!ifs) {
        outError = "Cannot open XML file";
        return false;
    }
    std::ostringstream ss;
    ss << ifs.rdbuf();
    XmlNode root;
    if (!parseXmlDom(ss.str(), root)) {
        outError = "Invalid XML or disallowed DOCTYPE/ENTITY";
        return false;
    }

    std::vector<const XmlNode*> dbs;
    for (const auto& c : root.children) {
        if (c.name == "lensdatabase") dbs.push_back(&c);
    }
    if (dbs.empty() && root.name == "lensdatabase") dbs.push_back(&root);

    for (const auto* db : dbs) {
        for (const auto& node : db->children) {
            if (node.name == "camera") {
                std::string maker = node.childText("maker");
                std::string model = node.childText("model");
                double crop = std::strtod(node.childText("cropfactor").c_str(), nullptr);
                if (!model.empty() && crop > 0.1) {
                    outCameras[lowerAscii(model)] = crop;
                    if (!maker.empty()) outCameras[lowerAscii(maker + " " + model)] = crop;
                }
            } else if (node.name == "lens") {
                LensProfile lp;
                lp.maker = node.childText("maker");
                lp.model = node.childText("model");
                lp.mount = node.childText("mount");
                std::string cropStr = node.childText("cropfactor");
                lp.crop = cropStr.empty() ? 1.0 : std::max(0.25, std::strtod(cropStr.c_str(), nullptr));
                if (lp.model.empty()) continue;

                if (const auto* cal = node.firstChild("calibration")) {
                    for (const auto& ce : cal->children) {
                        if (ce.name == "distortion") {
                            DistortionModel d;
                            d.model = ce.attr("model", "poly3");
                            d.focal = ce.attrNum("focal", 0.0);
                            d.k1 = ce.attrNum("k1", 0.0);
                            d.k2 = ce.attrNum("k2", 0.0);
                            d.a = ce.attrNum("a", 0.0);
                            d.b = ce.attrNum("b", 0.0);
                            d.c = ce.attrNum("c", 0.0);
                            d.d = 1 - d.a - d.b - d.c;
                            d.crop = lp.crop;
                            if (d.model == "poly3" || d.model == "poly5" || d.model == "ptlens")
                                lp.distortions.push_back(d);
                        } else if (ce.name == "tca") {
                            TCAModel t;
                            t.model = ce.attr("model", "linear");
                            t.focal = ce.attrNum("focal", 0.0);
                            t.kr = ce.attrNum("kr", 1.0);
                            t.kb = ce.attrNum("kb", 1.0);
                            t.vr = ce.attrNum("vr", t.kr);
                            t.vb = ce.attrNum("vb", t.kb);
                            t.cr = ce.attrNum("cr", 0.0);
                            t.cb = ce.attrNum("cb", 0.0);
                            t.br = ce.attrNum("br", 0.0);
                            t.bb = ce.attrNum("bb", 0.0);
                            t.crop = lp.crop;
                            if (t.model == "linear" || t.model == "poly3")
                                lp.tcas.push_back(t);
                        } else if (ce.name == "vignetting") {
                            VignettingModel v;
                            v.model = ce.attr("model", "pa");
                            v.focal = ce.attrNum("focal", 0.0);
                            v.aperture = ce.attrNum("aperture", 2.8);
                            v.distance = ce.attrNum("distance", 10.0);
                            v.k1 = ce.attrNum("k1", 0.0);
                            v.k2 = ce.attrNum("k2", 0.0);
                            v.k3 = ce.attrNum("k3", 0.0);
                            v.crop = lp.crop;
                            if (v.model == "pa")
                                lp.vignettings.push_back(v);
                        }
                    }
                }
                if (!lp.distortions.empty() || !lp.tcas.empty() || !lp.vignettings.empty()) {
                    lp.id = lp.title() + "|" + std::to_string(static_cast<int>(std::llround(lp.crop * 100)));
                    outProfiles.push_back(std::move(lp));
                }
            }
        }
    }
    return true;
}

bool LensProfileStore::reload(const fs::path& bundledDir, const fs::path& userDir) {
    std::vector<LensProfile> loaded;
    std::unordered_map<std::string, double> loadedCams;
    std::unordered_map<std::string, size_t> indexById;

    auto addFilesFrom = [&](const fs::path& dir) {
        std::error_code ec;
        if (dir.empty() || !fs::exists(dir, ec)) return;
        std::vector<fs::path> xmls;
        for (const auto& e : fs::directory_iterator(dir, ec)) {
            if (e.is_regular_file(ec) && lowerAscii(e.path().extension().string()) == ".xml") {
                xmls.push_back(e.path());
            }
        }
        std::sort(xmls.begin(), xmls.end());
        for (const auto& f : xmls) {
            std::vector<LensProfile> temp;
            std::string err;
            if (parseXmlFile(f, temp, loadedCams, err)) {
                for (auto& lp : temp) {
                    auto it = indexById.find(lp.id);
                    if (it != indexById.end()) {
                        loaded[it->second] = std::move(lp);
                    } else {
                        indexById[lp.id] = loaded.size();
                        loaded.push_back(std::move(lp));
                    }
                }
            }
        }
    };

    addFilesFrom(bundledDir);
    addFilesFrom(userDir);
    std::sort(loaded.begin(), loaded.end(), [](const auto& a, const auto& b) {
        return lowerAscii(a.title()) < lowerAscii(b.title());
    });

    std::lock_guard<std::mutex> lk(mutex_);
    profiles_ = std::move(loaded);
    cameras_ = std::move(loadedCams);
    return !profiles_.empty();
}

bool LensProfileStore::importXmlFile(const fs::path& xmlPath, const fs::path& userDir,
                                     int& outAddedOrUpdated, std::string& outError) {
    outAddedOrUpdated = 0;
    std::vector<LensProfile> parsed;
    std::unordered_map<std::string, double> parsedCams;
    if (!parseXmlFile(xmlPath, parsed, parsedCams, outError)) return false;
    if (parsed.empty()) {
        outError = "No valid lens profiles found in XML file";
        return false;
    }

    std::error_code ec;
    fs::create_directories(userDir, ec);
    fs::path dst = userDir / xmlPath.filename();
    fs::copy_file(xmlPath, dst, fs::copy_options::overwrite_existing, ec);
    if (ec) {
        outError = "Failed copying imported XML to user profiles directory";
        return false;
    }

    outAddedOrUpdated = static_cast<int>(parsed.size());
    std::lock_guard<std::mutex> lk(mutex_);
    for (const auto& kv : parsedCams) cameras_[kv.first] = kv.second;
    for (auto& lp : parsed) {
        auto it = std::find_if(profiles_.begin(), profiles_.end(), [&](const auto& p) { return p.id == lp.id; });
        if (it != profiles_.end()) *it = std::move(lp);
        else profiles_.push_back(std::move(lp));
    }
    std::sort(profiles_.begin(), profiles_.end(), [](const auto& a, const auto& b) {
        return lowerAscii(a.title()) < lowerAscii(b.title());
    });
    return true;
}

size_t LensProfileStore::profileCount() {
    std::lock_guard<std::mutex> lk(mutex_);
    return profiles_.size();
}

std::string LensProfileStore::listProfilesJson() {
    std::lock_guard<std::mutex> lk(mutex_);
    nlohmann::json arr = nlohmann::json::array();
    for (const auto& p : profiles_) {
        arr.push_back({
            {"id", p.id},
            {"title", p.title()},
            {"maker", p.maker},
            {"model", p.model},
            {"mount", p.mount},
            {"crop", p.crop},
            {"hasDistortion", !p.distortions.empty()},
            {"hasTCA", !p.tcas.empty()},
            {"hasVignetting", !p.vignettings.empty()}
        });
    }
    return arr.dump();
}

static nlohmann::json lensCorrectionToJson(const LensCorrection& lc, const std::string& method) {
    nlohmann::json j{
        {"name", lc.name},
        {"profileID", lc.profileID},
        {"selectionMethod", method},
        {"cameraCrop", lc.cameraCrop},
        {"enabled", lc.enabled},
        {"correctDistortion", lc.correctDistortion},
        {"correctTCA", lc.correctTCA},
        {"correctVignetting", lc.correctVignetting},
        {"autoCrop", lc.autoCrop}
    };
    if (lc.hasDistortion) {
        const auto& d = lc.distortion;
        std::array<double, 4> coefficients{d.a, d.b, d.c, d.d};
        if (d.model == "poly3") coefficients = {0.0, d.k1, 0.0, 1.0 - d.k1};
        if (d.model == "poly5") coefficients = {d.k2, d.k1, 0.0, 1.0};
        j["distortion"] = {
            {"model", d.model == "poly5" ? "poly5" : "ptlens"}, {"focal", d.focal}, {"crop", d.crop},
            {"aperture", 0.0}, {"distance", 0.0}, {"aspect", 1.5}, {"coefficients", coefficients}
        };
    }
    if (lc.hasTCA) {
        const auto& t = lc.tca;
        const std::array<double, 6> coefficients = t.model == "poly3"
            ? std::array<double, 6>{t.br, t.cr, t.vr, t.bb, t.cb, t.vb}
            : std::array<double, 6>{0.0, 0.0, t.kr, 0.0, 0.0, t.kb};
        j["tca"] = {
            {"model", "tca"}, {"focal", t.focal}, {"crop", t.crop}, {"aperture", 0.0},
            {"distance", 0.0}, {"aspect", 1.5}, {"coefficients", coefficients}
        };
    }
    if (lc.hasVignetting) {
        const auto& v = lc.vignetting;
        j["vignetting"] = {
            {"model", "pa"}, {"focal", v.focal}, {"crop", v.crop}, {"aperture", v.aperture},
            {"distance", v.distance}, {"aspect", 1.5}, {"coefficients", {v.k1, v.k2, v.k3, 1.0}}
        };
    }
    return j;
}

std::string LensProfileStore::resolveProfileJson(const std::string& profileId, double focal, double aperture,
                                                 double distance, double cameraCrop, const std::string& method) {
    std::lock_guard<std::mutex> lk(mutex_);
    for (const auto& p : profiles_) {
        if (p.id == profileId) {
            auto lc = p.resolve(focal, aperture, distance, cameraCrop, method);
            return lensCorrectionToJson(lc, method).dump();
        }
    }
    return "{}";
}

std::string LensProfileStore::autoMatchJson(const std::string& cameraModel, const std::string& lensModel,
                                            double focal, double aperture) {
    std::lock_guard<std::mutex> lk(mutex_);
    if (lensModel.empty()) return "{}";
    double crop = 1.0;
    auto camIt = cameras_.find(lowerAscii(cameraModel));
    if (camIt != cameras_.end()) crop = camIt->second;

    std::string q = lowerAscii(lensModel);
    std::vector<const LensProfile*> matches;
    for (const auto& p : profiles_) {
        if (crop < p.crop * 0.98) continue;
        std::string t = lowerAscii(p.title());
        if (t == q || t.find(q) != std::string::npos || q.find(lowerAscii(p.model)) != std::string::npos) {
            matches.push_back(&p);
        }
    }
    if (matches.size() == 1) {
        auto lc = matches[0]->resolve(focal > 0 ? focal : 50.0, aperture > 0 ? aperture : 5.6, 10.0, crop, "auto");
        return lensCorrectionToJson(lc, "auto").dump();
    }
    return "{}";
}

double LensProfileStore::computeAutoCropScale(const LensCorrection& lc) {
    if (!lc.autoCrop || !lc.correctDistortion || !lc.hasDistortion) return 1.0;
    const auto& d = lc.distortion;
    auto evalRd = [&](double r) -> double {
        if (d.model == "poly3") return r * (1.0 - d.k1 + d.k1 * r * r);
        if (d.model == "poly5") {
            double r2 = r * r;
            return r * (1.0 + d.k1 * r2 + d.k2 * r2 * r2);
        }
        if (d.model == "ptlens") {
            double k0 = d.d;
            return r * (((d.a * r + d.b) * r + d.c) * r + k0);
        }
        return r;
    };

    // Binary search uniform zoom factor >= 1.0 so edge samples fit cleanly inside source frame
    double rEdge = std::hypot(1.5, 1.0);
    double rd = evalRd(rEdge);
    if (rd <= rEdge * 1.0005) return 1.0;

    double lo = 1.0, hi = 2.5;
    for (int i = 0; i < 20; ++i) {
        double mid = 0.5 * (lo + hi);
        double rm = evalRd(rEdge / mid);
        if (rm <= rEdge) hi = mid;
        else lo = mid;
    }
    return std::clamp(hi, 1.0, 2.0);
}

gpu::LensUniforms LensProfileStore::buildUniforms(const LensCorrection& lc, int width, int height) {
    gpu::LensUniforms u{};
    double crop = lc.hasDistortion ? lc.distortion.crop : (lc.hasTCA ? lc.tca.crop : lc.vignetting.crop);
    double cropRatio = std::max(0.25, lc.cameraCrop) / std::max(0.25, crop);
    double autoScale = computeAutoCropScale(lc);

    u.scale = {static_cast<float>(autoScale),
               static_cast<float>(width) / std::max(1.0f, static_cast<float>(height)),
               0.5f * static_cast<float>(std::min(width, height)),
               static_cast<float>(lc.distortion.d)};
    u.cropFlags = {
        (lc.correctDistortion && lc.hasDistortion) ? 1.0f : 0.0f,
        (lc.correctTCA && lc.hasTCA) ? 1.0f : 0.0f,
        (lc.correctVignetting && lc.hasVignetting) ? 1.0f : 0.0f,
        static_cast<float>(cropRatio)
    };

    if (lc.hasDistortion) {
        float m = 0.0f;
        if (lc.distortion.model == "poly3") {
            m = 1.0f;
            u.dist = {m, static_cast<float>(lc.distortion.k1), 0.0f, 0.0f};
        } else if (lc.distortion.model == "poly5") {
            m = 2.0f;
            u.dist = {m, static_cast<float>(lc.distortion.k1), static_cast<float>(lc.distortion.k2), 0.0f};
        } else if (lc.distortion.model == "ptlens") {
            m = 3.0f;
            u.dist = {m, static_cast<float>(lc.distortion.a), static_cast<float>(lc.distortion.b), static_cast<float>(lc.distortion.c)};
        }
    }

    if (lc.hasTCA) {
        if (lc.tca.model == "poly3") {
            u.tca = {2.0f, static_cast<float>(lc.tca.vr), static_cast<float>(lc.tca.vb), 0.0f};
            u.tcaPoly = {static_cast<float>(lc.tca.cr), static_cast<float>(lc.tca.br),
                         static_cast<float>(lc.tca.cb), static_cast<float>(lc.tca.bb)};
        } else {
            u.tca = {1.0f, static_cast<float>(lc.tca.kr), static_cast<float>(lc.tca.kb), 0.0f};
        }
    }

    if (lc.hasVignetting) {
        u.vig = {1.0f, static_cast<float>(lc.vignetting.k1),
                 static_cast<float>(lc.vignetting.k2), static_cast<float>(lc.vignetting.k3)};
    }
    return u;
}

} // namespace phos::core
