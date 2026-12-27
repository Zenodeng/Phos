import AppKit
import SwiftUI

// MARK: - 主题预设

enum ThemePresetID: String, CaseIterable, Identifiable {
    case champagne
    case amberGold
    case glacierBlue
    case sageTeal
    case irisViolet
    case coralRose
    case titanium
    case system
    case custom

    var id: String { rawValue }

    static var selectablePresets: [ThemePresetID] {
        [.champagne, .amberGold, .glacierBlue, .sageTeal, .irisViolet, .coralRose, .titanium, .system]
    }

    var title: String {
        switch self {
        case .champagne: return "柔香槟金"
        case .amberGold: return "经典鎏金"
        case .glacierBlue: return "冰川蓝"
        case .sageTeal: return "松石青"
        case .irisViolet: return "暮山紫"
        case .coralRose: return "绯霞红"
        case .titanium: return "极简钛银"
        case .system: return "跟随系统"
        case .custom: return "自定义"
        }
    }

    struct Spec: Sendable {
        let hue: Double
        let saturation: Double
        let brightness: Double
        let glassStrength: Double
    }

    var spec: Spec? {
        switch self {
        case .champagne: return Spec(hue: 37.0 / 360.0, saturation: 0.44, brightness: 0.80, glassStrength: 0.42)
        case .amberGold: return Spec(hue: 36.0 / 360.0, saturation: 0.56, brightness: 0.79, glassStrength: 0.48)
        case .glacierBlue: return Spec(hue: 212.0 / 360.0, saturation: 0.62, brightness: 0.84, glassStrength: 0.45)
        case .sageTeal: return Spec(hue: 168.0 / 360.0, saturation: 0.52, brightness: 0.74, glassStrength: 0.44)
        case .irisViolet: return Spec(hue: 262.0 / 360.0, saturation: 0.52, brightness: 0.82, glassStrength: 0.45)
        case .coralRose: return Spec(hue: 348.0 / 360.0, saturation: 0.56, brightness: 0.84, glassStrength: 0.44)
        case .titanium: return Spec(hue: 36.0 / 360.0, saturation: 0.14, brightness: 0.72, glassStrength: 0.30)
        case .system, .custom: return nil
        }
    }

    var swatchColor: Color {
        if self == .system {
            return Color(nsColor: .controlAccentColor)
        }
        guard let spec else { return WorkspaceTokens.accent }
        let rgb = ThemeColorSnapshot.hsbToRGB(h: spec.hue, s: spec.saturation, b: spec.brightness)
        return Color(.sRGB, red: rgb.r, green: rgb.g, blue: rgb.b, opacity: 1)
    }
}

// MARK: - 线程安全色彩快照（供 NSColor 动态闭包跨线程安全读取）

struct ThemeColorSnapshot: Sendable, Equatable {
    struct RGB: Sendable, Equatable {
        let r: Double
        let g: Double
        let b: Double

        var nsColor: NSColor {
            NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
        }

        var swiftUIColor: Color {
            Color(.sRGB, red: r, green: g, blue: b, opacity: 1)
        }

        var hex: String {
            let ri = Int((max(0, min(1, r)) * 255).rounded())
            let gi = Int((max(0, min(1, g)) * 255).rounded())
            let bi = Int((max(0, min(1, b)) * 255).rounded())
            return String(format: "#%02X%02X%02X", ri, gi, bi)
        }
    }

    let revision: UInt64
    let useSystemAccent: Bool
    let glassTintStrength: Double
    let lightGold: RGB
    let darkGold: RGB
    let lightGoldFill: RGB
    let darkGoldFill: RGB
    let lightGlassTint: RGB
    let darkGlassTint: RGB
    let baseRGB: RGB

    static let `default`: ThemeColorSnapshot = {
        let spec = ThemePresetID.champagne.spec!
        return build(
            useSystem: false,
            hue: spec.hue,
            sat: spec.saturation,
            bri: spec.brightness,
            glassStrength: spec.glassStrength,
            revision: 1
        )
    }()

    static func clamp(_ value: Double, _ lo: Double, _ hi: Double) -> Double {
        min(max(value, lo), hi)
    }

    static func hsbToRGB(h: Double, s: Double, b: Double) -> RGB {
        let hue = ((h.truncatingRemainder(dividingBy: 1)) + 1).truncatingRemainder(dividingBy: 1)
        let sat = clamp(s, 0, 1)
        let bri = clamp(b, 0, 1)
        if sat <= 0.0001 {
            return RGB(r: bri, g: bri, b: bri)
        }
        let sector = hue * 6.0
        let i = Int(floor(sector)) % 6
        let f = sector - floor(sector)
        let p = bri * (1 - sat)
        let q = bri * (1 - sat * f)
        let t = bri * (1 - sat * (1 - f))
        switch i {
        case 0: return RGB(r: bri, g: t, b: p)
        case 1: return RGB(r: q, g: bri, b: p)
        case 2: return RGB(r: p, g: bri, b: t)
        case 3: return RGB(r: p, g: q, b: bri)
        case 4: return RGB(r: t, g: p, b: bri)
        default: return RGB(r: bri, g: p, b: q)
        }
    }

    static func luminance(_ rgb: RGB) -> Double {
        0.2126 * pow(max(0, rgb.r), 2.2)
            + 0.7152 * pow(max(0, rgb.g), 2.2)
            + 0.0722 * pow(max(0, rgb.b), 2.2)
    }

    static func build(
        useSystem: Bool,
        hue: Double,
        sat: Double,
        bri: Double,
        glassStrength: Double,
        revision: UInt64
    ) -> ThemeColorSnapshot {
        let h = ((hue.truncatingRemainder(dividingBy: 1)) + 1).truncatingRemainder(dividingBy: 1)
        let s = clamp(sat, 0, 1)
        let b = clamp(bri, 0.35, 0.95)
        let strength = clamp(glassStrength, 0, 1)

        // 浅底前景强调色：保证浅色背景上有足够对比度（≥ ~4.2:1）且维持清晰色相
        let lightSat0 = min(s * 1.06, 0.90)
        let lightBri0 = min(b, 0.78)
        let lightProbe = hsbToRGB(h: h, s: lightSat0, b: lightBri0)
        let lightLum = luminance(lightProbe)
        let lightBri = lightLum > 0.20
            ? clamp(lightBri0 * pow(0.20 / max(0.0001, lightLum), 1.0 / 2.2), 0.36, 0.78)
            : lightBri0
        let lightGold = hsbToRGB(h: h, s: lightSat0, b: lightBri)

        // 深底前景强调色：若相对亮度过低（如深蓝/深紫），抬升亮度并略微柔和饱和度
        let darkSat0 = min(s, 0.85)
        let darkBri0 = max(b, 0.80)
        let darkProbe = hsbToRGB(h: h, s: darkSat0, b: darkBri0)
        let darkLum = luminance(darkProbe)
        let darkSat = darkLum < 0.36 ? min(s, 0.68) : darkSat0
        let darkBri = darkLum < 0.36 ? min(0.95, darkBri0 + 0.14) : darkBri0
        let darkGold = hsbToRGB(h: h, s: darkSat, b: darkBri)

        let lightGoldFill = hsbToRGB(h: h, s: min(s * 0.96, 0.86), b: clamp(b * 0.92, 0.52, 0.82))
        let darkGoldFill = hsbToRGB(h: h, s: min(s * 0.95, 0.86), b: clamp(max(b, 0.78), 0.74, 0.92))

        let lightGlassTint = hsbToRGB(h: h, s: min(s * 1.04, 0.92), b: clamp(b * 0.96, 0.54, 0.88))
        let darkGlassTint = hsbToRGB(h: h, s: min(s * 1.00, 0.92), b: clamp(max(b, 0.80), 0.76, 0.94))

        return ThemeColorSnapshot(
            revision: revision,
            useSystemAccent: useSystem,
            glassTintStrength: strength,
            lightGold: lightGold,
            darkGold: darkGold,
            lightGoldFill: lightGoldFill,
            darkGoldFill: darkGoldFill,
            lightGlassTint: lightGlassTint,
            darkGlassTint: darkGlassTint,
            baseRGB: hsbToRGB(h: h, s: s, b: b)
        )
    }

    func glassTintOpacity(prominent: Bool, dark: Bool) -> Double {
        if prominent {
            return dark ? glassTintStrength * 0.84 : glassTintStrength * 0.76
        }
        return dark ? glassTintStrength * 0.66 : glassTintStrength * 0.56
    }

    func fallbackFillOpacity(prominent: Bool, dark: Bool) -> Double {
        max(0.10, prominent
            ? (dark ? glassTintStrength * 0.64 : glassTintStrength * 0.54)
            : (dark ? glassTintStrength * 0.52 : glassTintStrength * 0.42))
    }

    func accentColor(dark: Bool) -> Color {
        useSystemAccent ? Color.accentColor : (dark ? darkGold.swiftUIColor : lightGold.swiftUIColor)
    }

    func fillColor(dark: Bool) -> Color {
        useSystemAccent ? Color.accentColor : (dark ? darkGoldFill.swiftUIColor : lightGoldFill.swiftUIColor)
    }

    func glassTintColor(dark: Bool) -> Color {
        useSystemAccent ? Color.accentColor : (dark ? darkGlassTint.swiftUIColor : lightGlassTint.swiftUIColor)
    }
}

// MARK: - 全局主题偏好控制器（纯 UI 偏好，绝不写入照片旁档）

@MainActor
final class AppTheme: ObservableObject {
    static let shared = AppTheme()
    static let didChange = Notification.Name("PhosThemeDidChange")

    private enum DefaultsKey {
        static let preset = "phos.ui.theme.preset"
        static let hue = "phos.ui.theme.hue"
        static let saturation = "phos.ui.theme.saturation"
        static let brightness = "phos.ui.theme.brightness"
        static let glassStrength = "phos.ui.theme.glassStrength"
    }

    nonisolated private static let snapshotLock = NSLock()
    nonisolated(unsafe) private static var _snapshot: ThemeColorSnapshot = .default

    nonisolated static var currentSnapshot: ThemeColorSnapshot {
        snapshotLock.lock()
        let snap = _snapshot
        snapshotLock.unlock()
        return snap
    }

    private static func storeSnapshot(_ snapshot: ThemeColorSnapshot) {
        snapshotLock.lock()
        _snapshot = snapshot
        snapshotLock.unlock()
    }

    @Published private(set) var preset: ThemePresetID
    @Published private(set) var hue: Double
    @Published private(set) var saturation: Double
    @Published private(set) var brightness: Double
    @Published private(set) var glassTintStrength: Double
    @Published private(set) var revision: UInt64

    private init() {
        let defaults = UserDefaults.standard
        let defaultSpec = ThemePresetID.champagne.spec!
        let savedPreset = defaults.string(forKey: DefaultsKey.preset).flatMap(ThemePresetID.init(rawValue:)) ?? .champagne
        let baseSpec = savedPreset.spec ?? defaultSpec
        let loadedHue = defaults.object(forKey: DefaultsKey.hue) != nil
            ? defaults.double(forKey: DefaultsKey.hue)
            : baseSpec.hue
        let loadedSat = defaults.object(forKey: DefaultsKey.saturation) != nil
            ? defaults.double(forKey: DefaultsKey.saturation)
            : baseSpec.saturation
        let loadedBri = defaults.object(forKey: DefaultsKey.brightness) != nil
            ? defaults.double(forKey: DefaultsKey.brightness)
            : baseSpec.brightness
        let loadedStrength = defaults.object(forKey: DefaultsKey.glassStrength) != nil
            ? defaults.double(forKey: DefaultsKey.glassStrength)
            : baseSpec.glassStrength

        self.preset = savedPreset
        self.hue = ThemeColorSnapshot.clamp(loadedHue, 0, 1)
        self.saturation = ThemeColorSnapshot.clamp(loadedSat, 0, 1)
        self.brightness = ThemeColorSnapshot.clamp(loadedBri, 0.35, 0.95)
        self.glassTintStrength = ThemeColorSnapshot.clamp(loadedStrength, 0, 1)
        self.revision = 1

        let initial = ThemeColorSnapshot.build(
            useSystem: self.preset == .system,
            hue: self.hue,
            sat: self.saturation,
            bri: self.brightness,
            glassStrength: self.glassTintStrength,
            revision: self.revision
        )
        Self.storeSnapshot(initial)
    }

    private func commit(persist: Bool = true) {
        revision &+= 1
        let snap = ThemeColorSnapshot.build(
            useSystem: preset == .system,
            hue: hue,
            sat: saturation,
            bri: brightness,
            glassStrength: glassTintStrength,
            revision: revision
        )
        Self.storeSnapshot(snap)
        if persist {
            let defaults = UserDefaults.standard
            defaults.set(preset.rawValue, forKey: DefaultsKey.preset)
            defaults.set(hue, forKey: DefaultsKey.hue)
            defaults.set(saturation, forKey: DefaultsKey.saturation)
            defaults.set(brightness, forKey: DefaultsKey.brightness)
            defaults.set(glassTintStrength, forKey: DefaultsKey.glassStrength)
        }
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    func applyPreset(_ id: ThemePresetID) {
        if id == .system {
            preset = .system
            commit()
            return
        }
        if let spec = id.spec {
            preset = id
            hue = spec.hue
            saturation = spec.saturation
            brightness = spec.brightness
            glassTintStrength = spec.glassStrength
            commit()
        } else {
            preset = .custom
            commit()
        }
    }

    func updateFromColor(_ color: Color) {
        guard let ns = NSColor(color).usingColorSpace(.sRGB) else { return }
        var h: CGFloat = 0
        var s: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        ns.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        preset = .custom
        if s > 0.01 {
            hue = ThemeColorSnapshot.clamp(Double(h), 0, 1)
        }
        saturation = ThemeColorSnapshot.clamp(Double(s), 0, 1)
        brightness = ThemeColorSnapshot.clamp(Double(b), 0.35, 0.95)
        commit()
    }

    func setHue(_ value: Double) {
        let next = ThemeColorSnapshot.clamp(value, 0, 1)
        guard abs(next - hue) > 0.0001 || preset != .custom else { return }
        preset = .custom
        hue = next
        commit()
    }

    func setSaturation(_ value: Double) {
        let next = ThemeColorSnapshot.clamp(value, 0, 1)
        guard abs(next - saturation) > 0.0001 || preset != .custom else { return }
        preset = .custom
        saturation = next
        commit()
    }

    func setGlassTintStrength(_ value: Double) {
        let next = ThemeColorSnapshot.clamp(value, 0, 1)
        guard abs(next - glassTintStrength) > 0.0001 else { return }
        glassTintStrength = next
        commit()
    }

    func resetToDefault() {
        applyPreset(.champagne)
    }

    var currentBaseColor: Color {
        if preset == .system {
            return Color(nsColor: .controlAccentColor)
        }
        return ThemeColorSnapshot.hsbToRGB(h: hue, s: saturation, b: brightness).swiftUIColor
    }

    var hexString: String {
        if preset == .system {
            if let ns = NSColor.controlAccentColor.usingColorSpace(.sRGB) {
                return ThemeColorSnapshot.RGB(r: Double(ns.redComponent), g: Double(ns.greenComponent), b: Double(ns.blueComponent)).hex
            }
            return "SYSTEM"
        }
        return Self.currentSnapshot.baseRGB.hex
    }

    func accentColor(dark: Bool) -> Color {
        Self.currentSnapshot.accentColor(dark: dark)
    }

    func fillColor(dark: Bool) -> Color {
        Self.currentSnapshot.fillColor(dark: dark)
    }

    func glassTintColor(dark: Bool) -> Color {
        Self.currentSnapshot.glassTintColor(dark: dark)
    }

    func glassTintOpacity(prominent: Bool, dark: Bool) -> Double {
        Self.currentSnapshot.glassTintOpacity(prominent: prominent, dark: dark)
    }

    func fallbackFillOpacity(prominent: Bool, dark: Bool) -> Double {
        Self.currentSnapshot.fallbackFillOpacity(prominent: prominent, dark: dark)
    }
}

// MARK: - 主题颜色与实时演示弹窗

struct ThemeCustomizationSheet: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @ObservedObject private var appTheme = AppTheme.shared
    @AppStorage("rf.appearance") private var appearance = "system"
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.workspaceAccessibility) private var accessOptions
    @Environment(\.workspaceNativeGlassDisabled) private var disabledGlass
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    @State private var demoTab = 0
    @State private var demoMode = 1
    @State private var demoSliderValue: Double = 38
    @State private var demoSliderActive = false
    @State private var demoAISelected = true
    @State private var demoChipSelected = true

    private let presetColumns = [
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8),
        GridItem(.flexible(), spacing: 8)
    ]

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            headerSection
            liveDemoSection
            presetsSection
            customTuningSection
            footerSection
        }
        .padding(20)
        .frame(width: 580)
        .onExitCommand { dismiss() }
    }

    private var headerSection: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(L10n.tr("主题颜色与外观"))
                    .font(.system(size: 17, weight: .semibold))
                Text(L10n.tr("实时预览并自定义按钮、标签、滑杆与液态玻璃的着色强度。"))
                    .font(.system(size: 11.5))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }
            Spacer(minLength: 8)
            WorkspaceGlassSegmentedControl(selection: $appearance, options: ["system", "light", "dark"], fillWidth: false) { mode in
                Text(L10n.tr(mode == "system" ? "跟随系统" : mode == "light" ? "浅色" : "深色"))
                    .font(.system(size: 11, weight: .medium))
            }
            .controlSize(.small)
        }
    }

    private var liveDemoSection: some View {
        let dark = colorScheme == .dark
        let accent = appTheme.accentColor(dark: dark)
        let fill = appTheme.fillColor(dark: dark)

        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label(L10n.tr("实时演示"), systemImage: "sparkles.rectangle.stack")
                    .font(.system(size: 11.5, weight: .semibold))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
                Spacer()
                HStack(spacing: 5) {
                    Circle()
                        .fill(appTheme.preset == .system ? Color(nsColor: .controlAccentColor) : appTheme.currentBaseColor)
                        .frame(width: 8, height: 8)
                    Text("\(L10n.tr(appTheme.preset.title)) · \(appTheme.hexString)")
                        .workspaceNumericFont(size: 10.5, weight: .medium, monospaced: true)
                        .foregroundStyle(accent)
                }
                .padding(.horizontal, 8)
                .padding(.vertical, 3)
                .background(Color.primary.opacity(0.05), in: Capsule())
            }

            // 第一排：按钮与芯片实时演示
            HStack(spacing: 8) {
                Button {
                    demoSliderValue = demoSliderValue == 0 ? 38 : 0
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "sparkles").font(.system(size: 11.5))
                        Text(L10n.tr("自动")).font(.system(size: 11.5, weight: .medium))
                    }
                    .frame(maxWidth: .infinity).frame(height: 28)
                    .foregroundStyle(WorkspaceTokens.primaryText)
                    .modifier(WorkspaceGlassDecoration(selected: false, prominent: true, radius: 7))
                    .contentShape(Rectangle())
                }
                .buttonStyle(WorkspaceButtonStyle(chrome: false))

                Button {
                    demoTab = (demoTab + 1) % 3
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "crop").font(.system(size: 11))
                        Text(L10n.tr("构图建议")).font(.system(size: 11, weight: .medium))
                    }
                    .frame(height: 20)
                }
                .buttonStyle(WorkspaceButtonStyle())
                .controlSize(.small)

                Button {
                    demoAISelected.toggle()
                } label: {
                    Label(L10n.tr("AI 修图"), systemImage: "wand.and.stars")
                        .font(.system(size: 11, weight: .medium))
                        .frame(height: 20)
                }
                .buttonStyle(WorkspaceButtonStyle(selected: demoAISelected))
                .controlSize(.small)

                Button {
                    demoChipSelected.toggle()
                } label: {
                    Label(L10n.tr("预设"), systemImage: "square.grid.2x2")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .workspaceGlassChip(selected: demoChipSelected, capsule: true, compact: true)
                }
                .buttonStyle(WorkspacePlainButtonStyle())
            }

            // 第二排：检视器标签与模式分段器演示
            HStack(spacing: 12) {
                HStack(spacing: 3) {
                    let demoTabs: [(Int, String, String)] = [
                        (0, "sun.max", "明暗"),
                        (1, "paintpalette", "色彩"),
                        (2, "wand.and.rays", "细节")
                    ]
                    ForEach(demoTabs, id: \.0) { idx, symbol, label in
                        let selected = demoTab == idx
                        Button { demoTab = idx } label: {
                            VStack(spacing: 4) {
                                ZStack(alignment: .topTrailing) {
                                    Image(systemName: symbol)
                                        .font(.system(size: 12.5))
                                        .frame(width: 22, height: 16)
                                    if idx == 0 || idx == 1 {
                                        Circle()
                                            .fill(accent)
                                            .frame(width: 4.5, height: 4.5)
                                            .offset(x: 4, y: -2)
                                    }
                                }
                                Text(L10n.tr(label))
                                    .font(.system(size: 10, weight: .medium))
                                    .lineLimit(1)
                            }
                            .frame(maxWidth: .infinity).frame(height: 42)
                            .foregroundStyle(selected ? WorkspaceTokens.primaryText : WorkspaceTokens.secondaryText)
                            .background {
                                if selected {
                                    Color.clear.modifier(WorkspaceGlassDecoration(selected: true, radius: 9))
                                }
                            }
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                    }
                }
                .frame(maxWidth: .infinity)

                WorkspaceGlassSegmentedControl(selection: $demoMode, options: [0, 1], fillWidth: false) { mode in
                    Text(L10n.tr(mode == 0 ? "选片" : "编辑"))
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 6)
                }
                .controlSize(.small)
            }

            // 第三排：可拖动液态玻璃滑杆演示
            VStack(spacing: 4) {
                HStack(spacing: 5) {
                    Text(L10n.tr("曝光补偿"))
                        .font(.system(size: 12))
                        .foregroundStyle(WorkspaceTokens.primaryText)
                    if abs(demoSliderValue) > 0.1 {
                        Circle()
                            .fill(accent)
                            .frame(width: 4.5, height: 4.5)
                    }
                    Spacer()
                    Text(String(format: "%+.0f", demoSliderValue))
                        .workspaceNumericFont(size: 11, weight: .medium, monospaced: true)
                        .foregroundStyle(abs(demoSliderValue) > 0.1 ? accent : WorkspaceTokens.primaryText)
                        .padding(.horizontal, 6)
                        .frame(width: 56, height: 21)
                        .background(WorkspaceTokens.readoutColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .strokeBorder(demoSliderActive ? accent : WorkspaceTokens.hairline, lineWidth: demoSliderActive ? 1.3 : 0.5)
                                .allowsHitTesting(false)
                        )
                }
                demoTrackSlider(value: $demoSliderValue, range: -100...100, fill: fill, accent: accent)
            }
        }
        .padding(14)
        .background(Color.primary.opacity(dark ? 0.05 : 0.03), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(WorkspaceTokens.hairline, lineWidth: 0.6)
                .allowsHitTesting(false)
        )
    }

    private func demoTrackSlider(value: Binding<Double>, range: ClosedRange<Double>, fill: Color, accent: Color) -> some View {
        let span = max(0.0001, range.upperBound - range.lowerBound)
        let pos = ThemeColorSnapshot.clamp((value.wrappedValue - range.lowerBound) / span, 0, 1)
        let defaultPos = ThemeColorSnapshot.clamp((0 - range.lowerBound) / span, 0, 1)
        let dark = colorScheme == .dark
        let motionDisabled = reduceMotion || accessOptions.reduceMotion

        return GeometryReader { g in
            let thumbW: CGFloat = demoSliderActive ? 22 : 18
            let thumbH: CGFloat = demoSliderActive ? 13.5 : 11
            let pad: CGFloat = 11
            let usable = max(1, g.size.width - pad * 2)
            let centerY = g.size.height / 2
            let thumbX = pad + CGFloat(pos) * usable
            let anchorX = pad + CGFloat(defaultPos) * usable
            let fillMinX = min(thumbX, anchorX)
            let fillW = abs(thumbX - anchorX)

            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(dark ? 0.14 : 0.10))
                    .frame(height: 3.5)
                    .padding(.horizontal, pad)
                    .overlay(
                        Capsule(style: .continuous)
                            .stroke(Color.primary.opacity(dark ? 0.12 : 0.08), lineWidth: 0.4)
                            .padding(.horizontal, pad)
                    )

                if fillW > 0.5 {
                    Capsule(style: .continuous)
                        .fill(fill.opacity(demoSliderActive ? 0.94 : 0.82))
                        .frame(width: fillW, height: 3.5)
                        .offset(x: fillMinX)
                }

                Rectangle()
                    .fill(WorkspaceTokens.primaryText.opacity(dark ? 0.46 : 0.36))
                    .frame(width: 1.2, height: 9)
                    .position(x: anchorX, y: centerY)
                    .allowsHitTesting(false)

                demoSliderThumb(width: thumbW, height: thumbH, accent: accent, active: demoSliderActive)
                    .position(x: thumbX, y: centerY)
                    .workspaceMotion(motionDisabled ? nil : WorkspaceMotion.Spring.thumb, value: demoSliderActive)
            }
            .contentShape(Rectangle())
            .gesture(
                TapGesture(count: 2).onEnded { value.wrappedValue = 0 }
            )
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { drag in
                        demoSliderActive = true
                        let nextPos = ThemeColorSnapshot.clamp(Double((drag.location.x - pad) / usable), 0, 1)
                        value.wrappedValue = range.lowerBound + nextPos * span
                    }
                    .onEnded { _ in
                        demoSliderActive = false
                    }
            )
        }
        .frame(height: 20)
    }

    @ViewBuilder
    private func demoSliderThumb(width: CGFloat, height: CGFloat, accent: Color, active: Bool) -> some View {
        let dark = colorScheme == .dark
        let motionDisabled = reduceMotion || accessOptions.reduceMotion
        #if PHOS_NATIVE_GLASS
        if #available(macOS 26.0, *), !accessOptions.reduceTransparency && !reduceTransparency && !disabledGlass {
            let tintStrength = appTheme.glassTintStrength
            let thumbTint = (active && tintStrength > 0.01)
                ? appTheme.glassTintColor(dark: dark).opacity(tintStrength * 0.34)
                : nil
            Capsule(style: .continuous)
                .fill(Color.white.opacity(active ? (dark ? 0.14 : 0.22) : (dark ? 0.10 : 0.18)))
                .overlay(
                    Capsule(style: .continuous)
                        .stroke(
                            active ? accent.opacity(0.76) : Color.primary.opacity(dark ? 0.18 : 0.12),
                            lineWidth: active ? 1.0 : 0.45
                        )
                )
                .frame(width: width, height: height)
                .glassEffect(.regular.tint(thumbTint).interactive(!motionDisabled), in: Capsule())
        } else {
            demoSliderThumbFallback(width: width, height: height, accent: accent, active: active)
        }
        #else
        demoSliderThumbFallback(width: width, height: height, accent: accent, active: active)
        #endif
    }

    private func demoSliderThumbFallback(width: CGFloat, height: CGFloat, accent: Color, active: Bool) -> some View {
        Capsule(style: .continuous)
            .fill(colorScheme == .dark ? Color(white: 0.94) : Color.white)
            .overlay(
                Capsule(style: .continuous)
                    .stroke(active ? accent.opacity(0.85) : Color.black.opacity(0.24), lineWidth: active ? 1.2 : 0.65)
            )
            .shadow(color: .black.opacity(active ? 0.28 : 0.16), radius: active ? 2.5 : 1.2, x: 0, y: 1)
            .frame(width: width, height: height)
    }

    private var presetsSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("预设主题色"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(WorkspaceTokens.primaryText)

            LazyVGrid(columns: presetColumns, spacing: 8) {
                ForEach(ThemePresetID.selectablePresets) { preset in
                    let isSelected = appTheme.preset == preset
                    Button {
                        appTheme.applyPreset(preset)
                    } label: {
                        HStack(spacing: 7) {
                            if preset == .system {
                                Image(systemName: "circle.lefthalf.filled")
                                    .font(.system(size: 13))
                                    .foregroundStyle(Color(nsColor: .controlAccentColor))
                            } else {
                                Circle()
                                    .fill(preset.swatchColor)
                                    .frame(width: 12, height: 12)
                                    .overlay(Circle().stroke(Color.primary.opacity(0.16), lineWidth: 0.5))
                            }
                            Text(L10n.tr(preset.title))
                                .font(.system(size: 11.5, weight: isSelected ? .semibold : .medium))
                                .foregroundStyle(WorkspaceTokens.primaryText)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .frame(maxWidth: .infinity)
                        .workspaceGlassSurface(cornerRadius: 10, selected: isSelected, interactive: true)
                    }
                    .buttonStyle(WorkspacePlainButtonStyle())
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                }
            }
        }
    }

    private var customTuningSection: some View {
        let dark = colorScheme == .dark
        let accent = appTheme.accentColor(dark: dark)
        let hueColors = (0...8).map { Color(hue: Double($0) / 8.0, saturation: 0.78, brightness: 0.86) }
        let satColors = [
            Color(hue: appTheme.hue, saturation: 0.0, brightness: dark ? 0.75 : 0.65),
            Color(hue: appTheme.hue, saturation: 0.92, brightness: dark ? 0.88 : 0.78)
        ]
        let tintTrackColors = [
            Color.primary.opacity(dark ? 0.14 : 0.09),
            appTheme.glassTintColor(dark: dark).opacity(0.88)
        ]

        return VStack(alignment: .leading, spacing: 11) {
            HStack {
                ColorPicker(
                    L10n.tr("自定义主题色"),
                    selection: Binding(
                        get: { appTheme.currentBaseColor },
                        set: { appTheme.updateFromColor($0) }
                    ),
                    supportsOpacity: false
                )
                .font(.system(size: 12, weight: .semibold))
                Spacer()
                if appTheme.preset == .system {
                    Text(L10n.tr("跟随 macOS 系统强调色"))
                        .font(.system(size: 11))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                } else {
                    Text(appTheme.hexString)
                        .workspaceNumericFont(size: 11, weight: .medium, monospaced: true)
                        .foregroundStyle(accent)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(WorkspaceTokens.readoutColor, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 5, style: .continuous).stroke(WorkspaceTokens.hairline, lineWidth: 0.5))
                }
            }

            tuningRow(
                title: "色相",
                valueText: "\(Int((appTheme.hue * 360).rounded()))°",
                value: Binding(get: { appTheme.hue }, set: { appTheme.setHue($0) }),
                gradient: hueColors,
                disabled: appTheme.preset == .system
            )

            tuningRow(
                title: "饱和度",
                valueText: "\(Int((appTheme.saturation * 100).rounded()))%",
                value: Binding(get: { appTheme.saturation }, set: { appTheme.setSaturation($0) }),
                gradient: satColors,
                disabled: appTheme.preset == .system
            )

            tuningRow(
                title: "液态玻璃着色强度",
                valueText: "\(Int((appTheme.glassTintStrength * 100).rounded()))%",
                value: Binding(get: { appTheme.glassTintStrength }, set: { appTheme.setGlassTintStrength($0) }),
                gradient: tintTrackColors,
                disabled: false
            )
        }
        .padding(14)
        .background(Color.primary.opacity(dark ? 0.05 : 0.03), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .stroke(WorkspaceTokens.hairline, lineWidth: 0.6)
                .allowsHitTesting(false)
        )
    }

    private func tuningRow(
        title: String,
        valueText: String,
        value: Binding<Double>,
        gradient: [Color],
        disabled: Bool
    ) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(L10n.tr(title))
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundStyle(disabled ? WorkspaceTokens.secondaryText.opacity(0.6) : WorkspaceTokens.primaryText)
                Spacer()
                Text(valueText)
                    .workspaceNumericFont(size: 11, monospaced: true)
                    .foregroundStyle(disabled ? WorkspaceTokens.secondaryText.opacity(0.6) : WorkspaceTokens.secondaryText)
            }
            ZStack {
                Capsule(style: .continuous)
                    .fill(LinearGradient(colors: gradient, startPoint: .leading, endPoint: .trailing))
                    .frame(height: 6)
                    .padding(.horizontal, 8)
                    .opacity(disabled ? 0.40 : 0.90)
                Slider(value: value, in: 0...1)
                    .controlSize(.small)
                    .tint(disabled ? .secondary : appTheme.accentColor(dark: colorScheme == .dark))
                    .disabled(disabled)
            }
            .frame(height: 18)
        }
    }

    private var footerSection: some View {
        HStack {
            Button(L10n.tr("恢复默认")) {
                appTheme.resetToDefault()
            }
            .buttonStyle(WorkspaceButtonStyle())

            Spacer()

            Button(L10n.tr("完成")) {
                dismiss()
            }
            .buttonStyle(WorkspaceButtonStyle(prominent: true))
            .keyboardShortcut(.defaultAction)
        }
        .padding(.top, 2)
    }
}
