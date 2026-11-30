#include "core/edit_params.h"
#include <nlohmann/json.hpp>
#include <algorithm>
#include <cmath>

namespace phos::core {

bool ToneCurve::isIdentity() const {
    for (int i = 0; i <= 16; ++i) {
        double x = static_cast<double>(i) / 16.0;
        if (std::abs(evaluate(x) - x) > 0.002) return false;
    }
    return true;
}

double ToneCurve::evaluate(double x) const {
    static const std::vector<std::array<double, 2>> def = {{0.0, 0.0}, {1.0, 1.0}};
    const auto& p = points.size() >= 2 ? points : def;
    double xc = std::clamp(x, 0.0, 1.0);
    int n = static_cast<int>(p.size());
    if (xc <= p.front()[0]) return std::clamp(p.front()[1], 0.0, 1.0);
    if (xc >= p.back()[0]) return std::clamp(p.back()[1], 0.0, 1.0);

    int k = 0;
    for (int i = 0; i < n - 1; ++i) {
        if (xc <= p[i + 1][0]) { k = i; break; }
    }
    double h = p[k + 1][0] - p[k][0];
    if (h <= 1e-9) return std::clamp(p[k][1], 0.0, 1.0);

    auto secant = [&](int i) -> double {
        double dx = p[i + 1][0] - p[i][0];
        return dx > 1e-9 ? (p[i + 1][1] - p[i][1]) / dx : 0.0;
    };
    auto tangent = [&](int i) -> double {
        if (i == 0) return secant(0);
        if (i == n - 1) return secant(n - 2);
        double d0 = secant(i - 1), d1 = secant(i);
        return d0 * d1 <= 0.0 ? 0.0 : 0.5 * (d0 + d1);
    };

    double d = secant(k);
    double m0 = tangent(k), m1 = tangent(k + 1);
    if (std::abs(d) < 1e-9) {
        m0 = 0.0; m1 = 0.0;
    } else {
        double a = m0 / d, b = m1 / d;
        double s = a * a + b * b;
        if (s > 9.0) {
            double t = 3.0 / std::sqrt(s);
            m0 = t * a * d;
            m1 = t * b * d;
        }
    }

    double t = (xc - p[k][0]) / h;
    double t2 = t * t, t3 = t2 * t;
    double h00 = 2.0 * t3 - 3.0 * t2 + 1.0;
    double h10 = t3 - 2.0 * t2 + t;
    double h01 = -2.0 * t3 + 3.0 * t2;
    double h11 = t3 - t2;
    double v = h00 * p[k][1] + h10 * h * m0 + h01 * p[k + 1][1] + h11 * h * m1;
    return std::clamp(v, 0.0, 1.0);
}

bool EditParams::curvesOrGradingNeeded() const {
    return !curve.isIdentity() || !lumaCurve.isIdentity()
        || !curveR.isIdentity() || !curveG.isIdentity() || !curveB.isIdentity()
        || refineSat > 0.0 || !gradeShadow.isNeutral() || !gradeMid.isNeutral()
        || !gradeHigh.isNeutral() || calibShadowTint != 0.0 || gradeBlend != 50.0;
}

static ToneCurve parseCurve(const nlohmann::json& j, const char* key) {
    ToneCurve c;
    if (!j.contains(key) || !j[key].is_object()) return c;
    const auto& obj = j[key];
    if (obj.contains("points") && obj["points"].is_array()) {
        std::vector<std::array<double, 2>> pts;
        for (const auto& pair : obj["points"]) {
            if (pair.is_array() && pair.size() >= 2 && pair[0].is_number() && pair[1].is_number()) {
                pts.push_back({std::clamp(pair[0].get<double>(), 0.0, 1.0),
                               std::clamp(pair[1].get<double>(), 0.0, 1.0)});
            }
        }
        std::sort(pts.begin(), pts.end(), [](const auto& a, const auto& b) { return a[0] < b[0]; });
        if (pts.size() >= 2) c.points = std::move(pts);
    } else if (obj.contains("ys") && obj["ys"].is_array() && obj["ys"].size() == 5) {
        const double xs[5] = {0.0, 0.25, 0.5, 0.75, 1.0};
        std::vector<std::array<double, 2>> pts;
        for (int i = 0; i < 5; ++i) {
            if (obj["ys"][i].is_number()) {
                pts.push_back({xs[i], std::clamp(obj["ys"][i].get<double>(), 0.0, 1.0)});
            }
        }
        if (pts.size() == 5) c.points = std::move(pts);
    }
    return c;
}

static HSLBand parseBand(const nlohmann::json& j, const char* key) {
    HSLBand b;
    if (!j.contains(key) || !j[key].is_object()) return b;
    const auto& o = j[key];
    b.hue = o.value("hue", 0.0);
    b.sat = o.value("sat", 0.0);
    b.lum = o.value("lum", 0.0);
    return b;
}

static ColorGrade parseGrade(const nlohmann::json& j, const char* key) {
    ColorGrade g;
    if (!j.contains(key) || !j[key].is_object()) return g;
    const auto& o = j[key];
    g.hue = o.value("hue", 0.0);
    g.sat = o.value("sat", 0.0);
    g.lum = o.value("lum", 0.0);
    return g;
}

static PrimaryAdj parsePrimary(const nlohmann::json& j, const char* key) {
    PrimaryAdj p;
    if (!j.contains(key) || !j[key].is_object()) return p;
    const auto& o = j[key];
    p.hue = o.value("hue", 0.0);
    p.sat = o.value("sat", 0.0);
    return p;
}

static bool readLensCoefficients(const nlohmann::json& calibration, double* out, size_t length) {
    auto it = calibration.find("coefficients");
    if (it == calibration.end() || !it->is_array() || it->size() != length) return false;
    for (size_t i = 0; i < length; ++i) {
        if (!(*it)[i].is_number()) return false;
        double coefficient = (*it)[i].get<double>();
        if (!std::isfinite(coefficient) || std::abs(coefficient) > 10.0) return false;
        out[i] = coefficient;
    }
    return true;
}

static std::vector<BrushStroke> parseBrushStrokes(const nlohmann::json& m, const char* key) {
    std::vector<BrushStroke> strokes;
    auto list = m.find(key);
    if (list == m.end() || !list->is_array()) return strokes;
    for (const auto& entry : *list) {
        if (!entry.is_object()) continue;
        auto points = entry.find("pts");
        if (points == entry.end() || !points->is_array()) continue;
        BrushStroke stroke;
        stroke.radius = entry.value("radius", stroke.radius);
        stroke.feather = entry.value("feather", stroke.feather);
        stroke.erasing = entry.value("erasing", false);
        stroke.autoMask = entry.value("autoMask", false);
        stroke.autoMaskTolerance = entry.value("autoMaskTolerance", 0.16f);
        if (auto rgb = entry.find("sampleRGB"); rgb != entry.end() && rgb->is_array() && rgb->size() == 3 &&
            (*rgb)[0].is_number() && (*rgb)[1].is_number() && (*rgb)[2].is_number()) {
            stroke.hasSampleRGB = true;
            stroke.sampleRGB = {(*rgb)[0].get<float>(), (*rgb)[1].get<float>(), (*rgb)[2].get<float>()};
        }
        auto pressures = entry.find("pressures");
        for (size_t i = 0; i < points->size(); ++i) {
            const auto& xy = (*points)[i];
            if (!xy.is_array() || xy.size() < 2 || !xy[0].is_number() || !xy[1].is_number()) continue;
            stroke.points.push_back({xy[0].get<float>(), xy[1].get<float>()});
            if (pressures != entry.end() && pressures->is_array() && !pressures->empty())
                stroke.pressures.push_back(i < pressures->size() && (*pressures)[i].is_number() ? (*pressures)[i].get<float>() : 1.0f);
        }
        if (!stroke.points.empty()) strokes.push_back(std::move(stroke));
    }
    return strokes;
}

static MaskShape parseMaskShape(const nlohmann::json& m) {
    MaskShape shape;
    const auto kind = m.value("kind", "");
    if (kind == "linear") shape.kind = MaskKind::Linear;
    else if (kind == "radial") shape.kind = MaskKind::Radial;
    else if (kind == "colorRange") shape.kind = MaskKind::ColorRange;
    else if (kind == "luminanceRange") shape.kind = MaskKind::LuminanceRange;
    else if (kind == "brush") shape.kind = MaskKind::Brush;
    else if (kind == "depth") shape.kind = MaskKind::Depth;
    else if (kind == "person") shape.kind = MaskKind::Person;
    else if (kind == "sky") shape.kind = MaskKind::Sky;
    else if (kind == "subject") shape.kind = MaskKind::Subject;
    else if (kind == "foreground") shape.kind = MaskKind::Foreground;
    else if (kind == "background") shape.kind = MaskKind::Background;
    else if (kind == "faceSkin") shape.kind = MaskKind::FaceSkin;
    else if (kind == "bodySkin") shape.kind = MaskKind::BodySkin;
    else if (kind == "eyes") shape.kind = MaskKind::Eyes;
    else if (kind == "eyebrows") shape.kind = MaskKind::Eyebrows;
    else if (kind == "lips") shape.kind = MaskKind::Lips;
    else if (kind == "teeth") shape.kind = MaskKind::Teeth;
    else if (kind == "hair") shape.kind = MaskKind::Hair;
    else if (kind == "clothes") shape.kind = MaskKind::Clothes;
    if (shape.kind == MaskKind::Unsupported) return shape;

    shape.enabled = m.value("enabled", true);
    shape.inverted = m.value("inverted", false);
    const auto op = m.value("op", "add");
    shape.operation = op == "subtract" ? 1 : op == "intersect" ? 2 : 0;
    shape.x0 = m.value("x0", shape.x0);
    shape.y0 = m.value("y0", shape.y0);
    shape.x1 = m.value("x1", shape.x1);
    shape.y1 = m.value("y1", shape.y1);
    const float radius = m.value("radius", shape.radiusX);
    const auto version = m.find("gradientVersion");
    shape.legacyRadial = version == m.end() || !version->is_number_integer() || *version != 1;
    const auto radiusX = m.find("radiusX"), radiusY = m.find("radiusY");
    shape.radiusX = !shape.legacyRadial && radiusX != m.end() && radiusX->is_number() ? radiusX->get<float>() : radius;
    shape.radiusY = !shape.legacyRadial && radiusY != m.end() && radiusY->is_number() ? radiusY->get<float>() : radius;
    shape.feather = m.value("feather", shape.feather);
    shape.angle = m.value("radialAngle", shape.angle);
    shape.low = m.value("lumLow", shape.low);
    shape.high = m.value("lumHigh", shape.high);
    shape.soft = m.value("lumSoft", shape.soft);
    shape.tolerance = m.value("tolerance", shape.tolerance);
    auto rgb = m.find("sampleRGB");
    if (rgb != m.end() && rgb->is_array() && rgb->size() == 3) {
        for (size_t i = 0; i < 3; ++i)
            if ((*rgb)[i].is_number()) shape.sample[i] = (*rgb)[i].get<float>();
    }
    if (shape.kind == MaskKind::Brush || shape.kind == MaskKind::Depth) shape.strokes = parseBrushStrokes(m, "strokes");
    return shape;
}

static PointColorSwatch parsePointColor(const nlohmann::json& sw) {
    PointColorSwatch s;
    s.id = sw.value("id", "");
    s.name = sw.value("name", "");
    if (sw.contains("sampleRGB") && sw["sampleRGB"].is_array() && sw["sampleRGB"].size() >= 3) {
        for (int i = 0; i < 3; ++i) {
            if (sw["sampleRGB"][i].is_number()) s.sampleRGB[i] = sw["sampleRGB"][i].get<double>();
        }
    }
    s.hueShift = sw.value("hueShift", 0.0);
    s.chromaShift = sw.value("chromaShift", 0.0);
    s.lumaShift = sw.value("lumaShift", 0.0);
    s.range = sw.value("range", 0.4);
    s.hueRange = sw.value("hueRange", 0.45);
    s.chromaRange = sw.value("chromaRange", 0.6);
    s.lumaRange = sw.value("lumaRange", 0.7);
    s.enabled = sw.value("enabled", true);
    return s;
}

static EditParams parseLocalAdjustments(const nlohmann::json& a) {
    EditParams p;
    p.exposure = a.value("exposure", 0.0);
    p.contrast = a.value("contrast", 0.0);
    p.saturation = a.value("saturation", 0.0) * 0.5;
    p.temperature = a.value("temperature", 0.0);
    p.tint = a.value("tint", 0.0);
    p.clarity = a.value("clarity", 0.0);
    p.texture = a.value("texture", 0.0);
    p.highlights = a.value("highlights", 0.0);
    p.shadows = a.value("shadows", 0.0);
    p.whites = a.value("whites", 0.0);
    p.blacks = a.value("blacks", 0.0);
    p.dehaze = a.value("dehaze", 0.0);
    p.denoise = a.value("denoise", 0.0);
    p.sharpen = a.value("sharpen", 0.0) * 0.01;
    p.curve = parseCurve(a, "curve");
    p.localHueShift = a.value("hueShift", 0.0);
    if (auto sw = a.find("pointColor"); sw != a.end() && sw->is_object())
        p.pointColors.push_back(parsePointColor(*sw));
    p.clutName = a.value("clutName", "");
    p.clutStrength = a.value("clutStrength", 1.0);
    return p;
}

EditParams EditParams::fromJson(const std::string& jsonUtf8) {
    EditParams p;
    if (jsonUtf8.empty()) return p;
    auto j = nlohmann::json::parse(jsonUtf8, nullptr, false);
    if (j.is_discarded() || !j.is_object()) return p;
    try {

    p.temperature = j.value("temperature", p.temperature);
    p.tint = j.value("tint", p.tint);
    if (j.contains("whiteBalanceGains") && j["whiteBalanceGains"].is_array() && j["whiteBalanceGains"].size() == 3) {
        for (int i = 0; i < 3; ++i) {
            if (j["whiteBalanceGains"][i].is_number()) p.whiteBalanceGains[i] = j["whiteBalanceGains"][i].get<double>();
        }
    }
    p.exposure = j.value("exposure", p.exposure);
    p.contrast = j.value("contrast", p.contrast);
    p.contrastPivot = j.value("contrastPivot", p.contrastPivot);
    p.highlightRolloff = j.value("highlightRolloff", p.highlightRolloff);
    p.highlights = j.value("highlights", p.highlights);
    p.shadows = j.value("shadows", p.shadows);
    p.whites = j.value("whites", p.whites);
    p.blacks = j.value("blacks", p.blacks);
    p.clarity = j.value("clarity", p.clarity);
    p.texture = j.value("texture", p.texture);
    p.dehaze = j.value("dehaze", p.dehaze);
    p.hdrMode = j.value("hdrMode", p.hdrMode);
    p.hdrLimit = j.value("hdrLimit", p.hdrLimit);
    p.vibrance = j.value("vibrance", p.vibrance);
    p.saturation = j.value("saturation", p.saturation);

    p.curve = parseCurve(j, "curve");
    p.lumaCurve = parseCurve(j, "lumaCurve");
    p.curveR = parseCurve(j, "curveR");
    p.curveG = parseCurve(j, "curveG");
    p.curveB = parseCurve(j, "curveB");
    p.refineSat = j.value("refineSat", p.refineSat);

    if (j.contains("hsl") && j["hsl"].is_object()) {
        const auto& h = j["hsl"];
        p.hsl.red = parseBand(h, "red");
        p.hsl.orange = parseBand(h, "orange");
        p.hsl.yellow = parseBand(h, "yellow");
        p.hsl.green = parseBand(h, "green");
        p.hsl.aqua = parseBand(h, "aqua");
        p.hsl.blue = parseBand(h, "blue");
        p.hsl.purple = parseBand(h, "purple");
        p.hsl.magenta = parseBand(h, "magenta");
    }

    if (j.contains("pointColors") && j["pointColors"].is_array()) {
        for (const auto& sw : j["pointColors"]) {
            if (!sw.is_object()) continue;
            p.pointColors.push_back(parsePointColor(sw));
        }
    }

    p.gradeShadow = parseGrade(j, "gradeShadow");
    p.gradeMid = parseGrade(j, "gradeMid");
    p.gradeHigh = parseGrade(j, "gradeHigh");
    p.gradeBlend = j.value("gradeBlend", p.gradeBlend);
    p.gradeBalance = j.value("gradeBalance", p.gradeBalance);

    p.mono = j.value("mono", p.mono);
    p.monoRed = j.value("monoRed", p.monoRed);
    p.monoGreen = j.value("monoGreen", p.monoGreen);
    p.monoBlue = j.value("monoBlue", p.monoBlue);

    p.sharpen = j.value("sharpen", p.sharpen);
    p.sharpenRadius = j.value("sharpenRadius", p.sharpenRadius);
    p.sharpenDetail = j.value("sharpenDetail", p.sharpenDetail);
    p.sharpenMask = j.value("sharpenMask", p.sharpenMask);
    p.denoise = j.value("denoise", p.denoise);
    p.denoiseColor = j.value("denoiseColor", p.denoiseColor);
    p.aiDenoise = j.value("aiDenoise", p.aiDenoise);
    p.aiDenoiseDetail = j.value("aiDenoiseDetail", p.aiDenoiseDetail);
    p.superResolution = j.value("superResolution", p.superResolution);
    p.grain = j.value("grain", p.grain);
    p.grainSize = j.value("grainSize", p.grainSize);
    p.grainRoughness = j.value("grainRoughness", p.grainRoughness);

    p.vignette = j.value("vignette", p.vignette);
    p.vignetteStart = j.value("vignetteStart", p.vignetteStart);
    p.halation = j.value("halation", p.halation);
    p.halationThreshold = j.value("halationThreshold", p.halationThreshold);
    p.halationRadius = j.value("halationRadius", p.halationRadius);

    p.bokehAmount = j.value("bokehAmount", p.bokehAmount);
    p.bokehFocusDepth = j.value("bokehFocusDepth", p.bokehFocusDepth);
    p.bokehFocusRange = j.value("bokehFocusRange", p.bokehFocusRange);
    p.bokehBlades = j.value("bokehBlades", p.bokehBlades);
    p.bokehHighlightBoost = j.value("bokehHighlightBoost", p.bokehHighlightBoost);
    p.bokehCatEye = j.value("bokehCatEye", p.bokehCatEye);
    p.bokehAutoDepth = j.value("bokehAutoDepth", p.bokehAutoDepth);

    p.rawEmbeddedLensCorrection = j.value("rawEmbeddedLensCorrection", p.rawEmbeddedLensCorrection);
    if (j.contains("lensCorrection") && j["lensCorrection"].is_object()) {
        const auto& lc = j["lensCorrection"];
        p.lensCorrection.name = lc.value("name", "");
        if (auto profile = lc.find("profileID"); profile != lc.end() && profile->is_string())
            p.lensCorrection.profileID = profile->get<std::string>();
        p.lensCorrection.cameraCrop = lc.value("cameraCrop", 1.0);
        p.lensCorrection.enabled = lc.value("enabled", true);
        p.lensCorrection.correctDistortion = lc.value("correctDistortion", true);
        p.lensCorrection.correctTCA = lc.value("correctTCA", true);
        p.lensCorrection.correctVignetting = lc.value("correctVignetting", false);
        p.lensCorrection.autoCrop = lc.value("autoCrop", true);
        if (lc.contains("distortion") && lc["distortion"].is_object()) {
            const auto& d = lc["distortion"];
            p.lensCorrection.hasDistortion = true;
            p.lensCorrection.distortion.model = d.value("model", "poly3");
            p.lensCorrection.distortion.focal = d.value("focal", 0.0);
            p.lensCorrection.distortion.k1 = d.value("k1", 0.0);
            p.lensCorrection.distortion.k2 = d.value("k2", 0.0);
            p.lensCorrection.distortion.a = d.value("a", 0.0);
            p.lensCorrection.distortion.b = d.value("b", 0.0);
            p.lensCorrection.distortion.c = d.value("c", 0.0);
            auto& distortion = p.lensCorrection.distortion;
            distortion.crop = d.value("crop", 1.0);
            distortion.d = 1 - distortion.a - distortion.b - distortion.c;
            if (d.contains("coefficients")) {
                double values[4];
                p.lensCorrection.hasDistortion = readLensCoefficients(d, values, 4);
                if (p.lensCorrection.hasDistortion && distortion.model == "ptlens") {
                    distortion.a = values[0];
                    distortion.b = values[1];
                    distortion.c = values[2];
                    distortion.d = values[3];
                } else if (p.lensCorrection.hasDistortion && distortion.model == "poly5") {
                    distortion.k2 = values[0];
                    distortion.k1 = values[1];
                } else {
                    p.lensCorrection.hasDistortion = false;
                }
            }
        }
        if (lc.contains("tca") && lc["tca"].is_object()) {
            const auto& t = lc["tca"];
            p.lensCorrection.hasTCA = true;
            p.lensCorrection.tca.model = t.value("model", "linear");
            p.lensCorrection.tca.focal = t.value("focal", 0.0);
            p.lensCorrection.tca.kr = t.value("kr", 1.0);
            p.lensCorrection.tca.kb = t.value("kb", 1.0);
            p.lensCorrection.tca.vr = t.value("vr", 1.0);
            p.lensCorrection.tca.vb = t.value("vb", 1.0);
            p.lensCorrection.tca.cr = t.value("cr", 0.0);
            p.lensCorrection.tca.cb = t.value("cb", 0.0);
            p.lensCorrection.tca.br = t.value("br", 0.0);
            p.lensCorrection.tca.bb = t.value("bb", 0.0);
            auto& tca = p.lensCorrection.tca;
            tca.crop = t.value("crop", 1.0);
            if (t.contains("coefficients")) {
                double values[6];
                p.lensCorrection.hasTCA = tca.model == "tca" && readLensCoefficients(t, values, 6);
                if (p.lensCorrection.hasTCA) {
                    tca.model = "poly3";
                    tca.br = values[0];
                    tca.cr = values[1];
                    tca.vr = values[2];
                    tca.bb = values[3];
                    tca.cb = values[4];
                    tca.vb = values[5];
                }
            }
        }
        if (lc.contains("vignetting") && lc["vignetting"].is_object()) {
            const auto& v = lc["vignetting"];
            p.lensCorrection.hasVignetting = true;
            p.lensCorrection.vignetting.model = v.value("model", "pa");
            p.lensCorrection.vignetting.focal = v.value("focal", 0.0);
            p.lensCorrection.vignetting.aperture = v.value("aperture", 0.0);
            p.lensCorrection.vignetting.distance = v.value("distance", 10.0);
            p.lensCorrection.vignetting.k1 = v.value("k1", 0.0);
            p.lensCorrection.vignetting.k2 = v.value("k2", 0.0);
            p.lensCorrection.vignetting.k3 = v.value("k3", 0.0);
            auto& vignetting = p.lensCorrection.vignetting;
            vignetting.crop = v.value("crop", 1.0);
            if (v.contains("coefficients")) {
                double values[4];
                p.lensCorrection.hasVignetting = vignetting.model == "pa" && readLensCoefficients(v, values, 4);
                if (p.lensCorrection.hasVignetting) {
                    vignetting.k1 = values[0];
                    vignetting.k2 = values[1];
                    vignetting.k3 = values[2];
                }
            }
        }
    }
    p.caAmount = j.value("caAmount", p.caAmount);
    p.purpleFringe = j.value("purpleFringe", p.purpleFringe);
    p.perspectiveAuto = j.value("perspectiveAuto", p.perspectiveAuto);
    p.perspectiveV = j.value("perspectiveV", p.perspectiveV);
    p.perspectiveH = j.value("perspectiveH", p.perspectiveH);
    p.uprightConstrainCrop = j.value("uprightConstrainCrop", p.uprightConstrainCrop);
    if (auto ug = j.find("uprightGuides"); ug != j.end() && ug->is_array()) {
        for (const auto& g : *ug) {
            if (!g.is_object()) continue;
            UprightGuide item;
            item.x0 = std::clamp(g.value("x0", 0.0), 0.0, 1.0);
            item.y0 = std::clamp(g.value("y0", 0.0), 0.0, 1.0);
            item.x1 = std::clamp(g.value("x1", 0.0), 0.0, 1.0);
            item.y1 = std::clamp(g.value("y1", 0.0), 0.0, 1.0);
            p.uprightGuides.push_back(item);
        }
    }

    p.rawDecoderMode = j.value("rawDecoderMode", p.rawDecoderMode);
    p.libRawHighlightMode = std::clamp(j.value("libRawHighlightMode", p.libRawHighlightMode), 0, 9);
    p.cameraProfileName = j.value("cameraProfileName", p.cameraProfileName);
    p.cameraProfileAmount = std::clamp(j.value("cameraProfileAmount", p.cameraProfileAmount), 0.0, 2.0);

    p.primRed = parsePrimary(j, "primRed");
    p.primGreen = parsePrimary(j, "primGreen");
    p.primBlue = parsePrimary(j, "primBlue");
    p.calibShadowTint = j.value("calibShadowTint", p.calibShadowTint);

    p.clutName = j.value("clutName", p.clutName);
    p.clutStrength = j.value("clutStrength", p.clutStrength);
    p.clutHighlightProtect = j.value("clutHighlightProtect", p.clutHighlightProtect);
    p.filmPrintPreset = j.value("filmPrintPreset", p.filmPrintPreset);
    p.filmPrintStrength = std::clamp(j.value("filmPrintStrength", p.filmPrintStrength), 0.0, 1.0);
    p.filmPrintLatitude = std::clamp(j.value("filmPrintLatitude", p.filmPrintLatitude), -100.0, 100.0);
    p.filmPrintDIR = std::clamp(j.value("filmPrintDIR", p.filmPrintDIR), -100.0, 100.0);
    p.filmPrintPreFlash = std::clamp(j.value("filmPrintPreFlash", p.filmPrintPreFlash), -100.0, 100.0);
    p.filmPrintWarmth = std::clamp(j.value("filmPrintWarmth", p.filmPrintWarmth), -100.0, 100.0);

    p.rotation = j.value("rotation", p.rotation);
    p.flipped = j.value("flipped", p.flipped);
    p.straighten = j.value("straighten", p.straighten);
    p.cropX = j.value("cropX", p.cropX);
    p.cropY = j.value("cropY", p.cropY);
    p.cropW = j.value("cropW", p.cropW);
    p.cropH = j.value("cropH", p.cropH);

    if (auto list = j.find("masks"); list != j.end() && list->is_array()) {
        for (const auto& object : *list) {
            if (!object.is_object()) continue;
            auto adjustment = object.find("adjust");
            try {
                LocalMask mask;
                mask.id = object.value("id", "");
                mask.refineEdges = object.value("refineEdges", true);
                mask.base = parseMaskShape(object);
                if (mask.base.kind == MaskKind::Unsupported) continue;
                if (adjustment != object.end() && adjustment->is_object()) mask.adjustment = parseLocalAdjustments(*adjustment);
                else if (mask.base.kind != MaskKind::Depth) continue;
                mask.refinements = parseBrushStrokes(object, "refinements");
                if (auto parts = object.find("components"); parts != object.end() && parts->is_array()) {
                    for (const auto& part : *parts)
                        if (part.is_object()) mask.components.push_back(parseMaskShape(part));
                }
                p.masks.push_back(std::move(mask));
            } catch (const nlohmann::json::exception&) {
                // A malformed mask does not invalidate the other edits.
            }
        }
    }

    if (auto list = j.find("retouchSpots"); list != j.end() && list->is_array()) {
        for (const auto& object : *list) {
            if (!object.is_object()) continue;
            try {
                auto points = object.find("points");
                if (points == object.end() || !points->is_array()) continue;
                RetouchRegion spot;
                const auto mode = object.value("mode", "heal");
                spot.mode = mode == "clone" ? RetouchKind::Clone : mode == "remove" || mode == "patch"
                    ? RetouchKind::Remove : RetouchKind::Heal;
                spot.enabled = object.value("enabled", true);
                spot.opacity = object.value("opacity", 1.0f);
                spot.shape.radius = object.value("radius", 0.025f);
                spot.shape.feather = object.value("feather", 0.5f);
                for (const auto& point : *points) {
                    if (point.is_array() && point.size() >= 2 && point[0].is_number() && point[1].is_number())
                        spot.shape.points.push_back({point[0].get<float>(), point[1].get<float>()});
                }
                auto x = object.find("sourceX"), y = object.find("sourceY");
                if (x != object.end() && y != object.end() && x->is_number() && y->is_number()) {
                    spot.hasSource = true;
                    spot.sourceX = std::clamp(x->get<float>(), 0.0f, 1.0f);
                    spot.sourceY = std::clamp(y->get<float>(), 0.0f, 1.0f);
                }
                if (!spot.shape.points.empty()) p.retouch.push_back(std::move(spot));
            } catch (const nlohmann::json::exception&) {
                // A malformed region does not invalidate the other edits.
            }
        }
    }
    } catch (const nlohmann::json::exception&) {
        // Malformed/null field in JSON falls back to parsed fields so far without throwing across C-ABI.
    }

    return p;
}

} // namespace phos::core
