import SwiftUI
import AppKit

/// 精密滑动水平角度刻度尺（类似 Apple Photos / Lightroom 角度转盘）：
/// 支持直接水平拖动、Option 键微调、0° 磁吸、双击归零、键盘数值输入、画布拉线找平与自动水平。
struct LevelRulerControl: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    var compact: Bool = false

    @State private var dragToken: ParameterEditCoordinator.Token?
    @State private var dragStartAngle: Double?
    @State private var editingNumber = false
    @State private var draftNumber = ""
    @FocusState private var numberFocused: Bool

    private var angle: Double { s.params.straighten }
    private var formattedAngle: String {
        let rounded = (angle * 10.0).rounded() / 10.0
        if abs(rounded) < 0.05 { return "0.0°" }
        return String(format: "%+.1f°", rounded)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: compact ? 4 : 6) {
            if compact {
                HStack(spacing: 5) {
                    Text(L10n.tr("角度"))
                        .font(.system(size: 10.5, weight: .medium))
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .lineLimit(1)
                    angleReadoutControl
                    angleResetButton
                    Spacer(minLength: 2)
                    levelLineButton
                    autoLevelButton
                }
            } else {
                // 宽/窄检视器与英文下均拆成双行顶栏，避免标题与胶囊折行挤压。
                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 5) {
                        Text(L10n.tr("水平校正"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(WorkspaceTokens.primaryText)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Spacer(minLength: 2)
                        angleResetButton
                        angleReadoutControl
                    }
                    HStack(spacing: 6) {
                        levelLineButton
                        autoLevelButton
                        Spacer(minLength: 0)
                    }
                }
            }

            // 滑动刻度尺轨道
            HStack(spacing: 6) {
                Button { nudgeAngle(-0.2) } label: {
                    Image(systemName: "minus")
                        .font(.system(size: 9.5, weight: .bold))
                        .frame(width: 18, height: compact ? 26 : 30)
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspacePlainButtonStyle())
                .disabled(s.source == nil || angle <= -44.9)
                .help(L10n.tr("逆时针微调 0.2°"))

                rulerTrack
                    .frame(height: compact ? 28 : 34)

                Button { nudgeAngle(0.2) } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 9.5, weight: .bold))
                        .frame(width: 18, height: compact ? 26 : 30)
                        .foregroundStyle(WorkspaceTokens.secondaryText)
                        .contentShape(Rectangle())
                }
                .buttonStyle(WorkspacePlainButtonStyle())
                .disabled(s.source == nil || angle >= 44.9)
                .help(L10n.tr("顺时针微调 0.2°"))
            }

            if !compact {
                Toggle(L10n.tr("旋转时自动裁边防黑角"), isOn: Binding(
                    get: { s.cropConstrainToImage },
                    set: { next in
                        s.cropConstrainToImage = next
                        if next && abs(s.params.straighten) >= 0.01 {
                            let token = s.parameterEdits.begin()
                            s.setStraighten(s.params.straighten, constrain: true)
                            if s.parameterEdits.complete(token) { s.endEdit() }
                        }
                    }
                ))
                .font(.system(size: 10.5))
                .foregroundStyle(WorkspaceTokens.secondaryText)
                .help(L10n.tr("开启后调整角度时自动贴合无黑角内接画面；回到 0° 时自动恢复全幅"))
            }
        }
    }

    private var angleReadoutControl: some View {
        Group {
            if editingNumber {
                TextField("0.0", text: $draftNumber)
                    .textFieldStyle(.plain)
                    .font(.system(size: 11, weight: .semibold, design: .monospaced))
                    .monospacedDigit()
                    .multilineTextAlignment(.center)
                    .foregroundStyle(WorkspaceTokens.primaryText)
                    .frame(width: 54, height: 20)
                    .background(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .fill(WorkspaceTokens.readoutColor)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .strokeBorder(WorkspaceTokens.accent, lineWidth: 1.2)
                    )
                    .focused($numberFocused)
                    .onSubmit { commitDraftAngle() }
                    .onExitCommand { editingNumber = false; numberFocused = false }
                    .onChange(of: numberFocused) { _, active in
                        if !active && editingNumber { commitDraftAngle() }
                    }
            } else {
                Button {
                    draftNumber = String(format: "%.1f", angle)
                    editingNumber = true
                    numberFocused = true
                } label: {
                    Text(formattedAngle)
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .monospacedDigit()
                        .foregroundStyle(abs(angle) >= 0.05 ? WorkspaceTokens.accent : WorkspaceTokens.secondaryText)
                        .padding(.horizontal, 7)
                        .frame(minWidth: 50)
                        .frame(height: 20)
                        .workspaceGlassChip(selected: abs(angle) >= 0.05, capsule: true, compact: true)
                }
                .buttonStyle(WorkspacePlainButtonStyle())
                .help(L10n.tr("点击输入角度（-45° 至 +45°），双击刻度尺归零"))
            }
        }
    }

    @ViewBuilder
    private var angleResetButton: some View {
        if abs(angle) >= 0.05 {
            Button {
                s.parameterEdits.finishCurrent()
                s.setStraighten(0)
                s.endEdit()
            } label: {
                Image(systemName: "arrow.uturn.backward.circle.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceTokens.secondaryText)
            }
            .buttonStyle(WorkspacePlainButtonStyle())
            .help(L10n.tr("水平角度归零"))
        }
    }

    private var levelLineButton: some View {
        Button {
            s.straightenLineToolActive.toggle()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: "level")
                    .font(.system(size: 10.5, weight: .medium))
                Text(L10n.tr(s.straightenLineToolActive ? "画线中" : "拉线"))
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(WorkspaceTokens.primaryText)
            .workspaceGlassChip(selected: s.straightenLineToolActive, capsule: true, compact: true)
        }
        .buttonStyle(WorkspacePlainButtonStyle())
        .disabled(s.source == nil)
        .help(L10n.tr("在画布沿地平线或竖直边缘拖一条线，松手即自动校平"))
    }

    private var autoLevelButton: some View {
        Button {
            s.autoStraighten()
        } label: {
            HStack(spacing: 3) {
                if s.autoLevelRunning {
                    ProgressView().controlSize(.mini)
                } else {
                    Image(systemName: "wand.and.stars")
                        .font(.system(size: 10.5, weight: .medium))
                }
                Text(L10n.tr(s.autoLevelRunning ? "检测中…" : "自动"))
                    .font(.system(size: 10.5, weight: .medium))
                    .lineLimit(1)
            }
            .padding(.horizontal, 8).padding(.vertical, 3)
            .foregroundStyle(WorkspaceTokens.primaryText)
            .workspaceGlassChip(selected: false, capsule: true, compact: true)
        }
        .buttonStyle(WorkspacePlainButtonStyle())
        .disabled(s.source == nil || s.autoLevelRunning)
        .help(L10n.tr("智能检测地平线与建筑直线，自动水平并防黑角裁切"))
    }

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.workspaceAccessibility) private var accessOptions

    private var rulerTrack: some View {
        let ptsPerDeg: CGFloat = compact ? 8.5 : 7.5
        let isLight = colorScheme == .light
        let trackFill = isLight ? WorkspaceTokens.readoutColor : (compact ? Color.black.opacity(0.45) : Color.black.opacity(0.28))
        let tickMajor = isLight ? WorkspaceTokens.primaryText.opacity(0.78) : Color.white.opacity(0.84)
        let tickWhole = isLight ? WorkspaceTokens.secondaryText.opacity(0.48) : Color.white.opacity(0.44)
        let tickHalf = isLight ? WorkspaceTokens.secondaryText.opacity(0.22) : Color.white.opacity(0.18)
        let labelColor = isLight ? WorkspaceTokens.secondaryText.opacity(0.85) : Color.white.opacity(0.72)
        return ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(trackFill)
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(WorkspaceTokens.hairline, lineWidth: 0.6)
                )

            Canvas { ctx, size in
                let midX = size.width * 0.5
                let baseY = size.height
                let cur = s.params.straighten

                for step in -90...90 {
                    let deg = Double(step) * 0.5
                    let x = midX + CGFloat(deg - cur) * ptsPerDeg
                    guard x >= -16 && x <= size.width + 16 else { continue }

                    let isMajor10 = step % 20 == 0
                    let isMajor5 = step % 10 == 0
                    let isWhole = step % 2 == 0
                    if !isWhole && ptsPerDeg < 7.0 { continue }

                    let edgeDist = min(x, size.width - x)
                    let edgeAlpha = min(1.0, max(0.0, Double(edgeDist / 18.0)))
                    let tickH: CGFloat = isMajor5 ? (compact ? 12 : 14) : (isWhole ? (compact ? 7.5 : 8.5) : 4.5)
                    let lineW: CGFloat = step == 0 ? 1.6 : (isMajor5 ? 1.2 : 0.8)
                    let baseColor: Color = step == 0
                        ? WorkspaceTokens.accent
                        : (isMajor5 ? tickMajor : (isWhole ? tickWhole : tickHalf))

                    var path = Path()
                    path.move(to: CGPoint(x: x, y: baseY - 3))
                    path.addLine(to: CGPoint(x: x, y: baseY - 3 - tickH))
                    ctx.stroke(path, with: .color(baseColor.opacity(edgeAlpha)), lineWidth: lineW)

                    if isMajor10 && !compact {
                        let label = step == 0 ? "0" : "\(step / 2)"
                        let text = Text(label).font(.system(size: 9.5, weight: step == 0 ? .bold : .medium, design: .monospaced).monospacedDigit())
                            .foregroundColor((step == 0 ? WorkspaceTokens.accent : labelColor).opacity(edgeAlpha))
                        ctx.draw(text, at: CGPoint(x: x, y: 8.0), anchor: .center)
                    }
                }
            }
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .allowsHitTesting(false)

            // 固定中心指针
            VStack(spacing: 0) {
                TrianglePointer()
                    .fill(WorkspaceTokens.accent)
                    .frame(width: 7, height: 4.5)
                Rectangle()
                    .fill(WorkspaceTokens.accent)
                    .frame(width: 1.8)
            }
            .padding(.vertical, 2)
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .gesture(
            TapGesture(count: 2)
                .onEnded {
                    guard s.source != nil else { return }
                    let tok = s.parameterEdits.begin()
                    s.setStraighten(0)
                    if s.parameterEdits.complete(tok) { s.endEdit() }
                }
        )
        .simultaneousGesture(
            DragGesture(minimumDistance: 1)
                .onChanged { v in
                    guard s.source != nil else { return }
                    if dragStartAngle == nil {
                        dragToken = s.parameterEdits.begin()
                        dragStartAngle = s.params.straighten
                        s.straightenLineToolActive = false
                        // 校准网格淡入：它是拖动时才出现的辅助层，硬切会闪一下。
                        withAnimation(reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.fade(options: accessOptions)) {
                            s.straightenGridActive = true
                        }
                    }
                    guard let start = dragStartAngle, s.parameterEdits.valid(dragToken) else { return }
                    let fine = NSEvent.modifierFlags.contains(.option)
                    let scale: Double = fine ? 0.25 : 1.0
                    let delta = -Double(v.translation.width / ptsPerDeg) * scale
                    var next = min(max(start + delta, -45.0), 45.0)
                    if !fine && abs(next) < 0.28 { next = 0.0 }
                    s.setStraighten(next)
                }
                .onEnded { _ in
                    // 网格淡出，与淡入对称。
                    withAnimation(reduceMotion || accessOptions.reduceMotion ? nil : WorkspaceMotion.fade(options: accessOptions)) {
                        s.straightenGridActive = false
                    }
                    if dragStartAngle != nil {
                        if s.parameterEdits.complete(dragToken) { s.endEdit() }
                    }
                    dragStartAngle = nil
                    dragToken = nil
                }
        )
        .accessibilityLabel(L10n.tr("水平角度刻度尺"))
    }

    private func nudgeAngle(_ delta: Double) {
        guard s.source != nil else { return }
        let tok = s.parameterEdits.begin()
        s.setStraighten(s.params.straighten + delta)
        if s.parameterEdits.complete(tok) { s.endEdit() }
    }

    private func commitDraftAngle() {
        defer { editingNumber = false; numberFocused = false }
        let cleaned = draftNumber.replacingOccurrences(of: "°", with: "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard let v = ParameterInputPolicy.value(cleaned, in: -45...45) else { return }
        let tok = s.parameterEdits.begin()
        s.setStraighten(v)
        if s.parameterEdits.complete(tok) { s.endEdit() }
    }
}

private struct TrianglePointer: Shape {
    func path(in rect: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        p.addLine(to: CGPoint(x: rect.midX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}

/// 拖动水平刻度尺时在画布显示的 9×9 精密对齐参考网格
struct PrecisionAlignmentGrid: View {
    var body: some View {
        Canvas { ctx, size in
            var fine = Path()
            for i in 1..<10 {
                let fx = size.width * CGFloat(i) / 10.0
                fine.move(to: CGPoint(x: fx, y: 0)); fine.addLine(to: CGPoint(x: fx, y: size.height))
                let fy = size.height * CGFloat(i) / 10.0
                fine.move(to: CGPoint(x: 0, y: fy)); fine.addLine(to: CGPoint(x: size.width, y: fy))
            }
            ctx.stroke(fine, with: .color(.black.opacity(0.28)), lineWidth: 1.4)
            ctx.stroke(fine, with: .color(.white.opacity(0.45)), lineWidth: 0.6)

            var center = Path()
            center.move(to: CGPoint(x: size.width * 0.5, y: 0)); center.addLine(to: CGPoint(x: size.width * 0.5, y: size.height))
            center.move(to: CGPoint(x: 0, y: size.height * 0.5)); center.addLine(to: CGPoint(x: size.width, y: size.height * 0.5))
            ctx.stroke(center, with: .color(WorkspaceTokens.accent.opacity(0.7)), lineWidth: 1.0)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// 画布直接拉线找平叠层（拖一条地平线或竖直柱线，松手立刻拉平）
struct StraightenLineOverlay: View {
    @ObservedObject private var interfaceLanguage = AppLanguage.shared
    @EnvironmentObject var s: AppState
    let frameSize: CGSize
    @State private var startPt: CGPoint?
    @State private var endPt: CGPoint?

    var body: some View {
        ZStack {
            if let a = startPt, let b = endPt {
                let dx = Double(b.x - a.x), dy = Double(b.y - a.y)
                let len = hypot(dx, dy)
                Path { p in
                    p.move(to: a)
                    p.addLine(to: b)
                }
                .stroke(Color.black.opacity(0.55), style: StrokeStyle(lineWidth: 3.2, lineCap: .round))
                .allowsHitTesting(false)

                Path { p in
                    p.move(to: a)
                    p.addLine(to: b)
                }
                .stroke(WorkspaceTokens.accent, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
                .allowsHitTesting(false)

                Circle().fill(.white).overlay(Circle().stroke(WorkspaceTokens.accent, lineWidth: 1.5)).frame(width: 9, height: 9).position(a).allowsHitTesting(false)
                Circle().fill(.white).overlay(Circle().stroke(WorkspaceTokens.accent, lineWidth: 1.5)).frame(width: 9, height: 9).position(b).allowsHitTesting(false)

                if len >= 12 {
                    let isHoriz = abs(dx) >= abs(dy)
                    let deg: Double = {
                        var vx = dx, vy = dy
                        if isHoriz {
                            if vx < 0 { vx = -vx; vy = -vy }
                            return atan2(vy, vx) * 180.0 / .pi
                        } else {
                            if vy < 0 { vx = -vx; vy = -vy }
                            return atan2(-vx, vy) * 180.0 / .pi
                        }
                    }()
                    let mid = CGPoint(x: (a.x + b.x) * 0.5, y: max(22, (a.y + b.y) * 0.5 - 22))
                    Text(String(format: "%@ %+.1f°", L10n.tr(isHoriz ? "水平线" : "竖直线"), deg))
                        .font(.system(size: 11, weight: .semibold, design: .monospaced))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 3)
                        .background(Capsule(style: .continuous).fill(Color.black.opacity(0.75)))
                        .overlay(Capsule(style: .continuous).stroke(Color.white.opacity(0.22), lineWidth: 0.7))
                        .position(mid)
                        .allowsHitTesting(false)
                }
            }
        }
        .frame(width: frameSize.width, height: frameSize.height)
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0, coordinateSpace: .local)
                .onChanged { v in
                    if startPt == nil { startPt = v.startLocation }
                    endPt = CGPoint(
                        x: min(max(v.location.x, 0), frameSize.width),
                        y: min(max(v.location.y, 0), frameSize.height)
                    )
                }
                .onEnded { v in
                    let p0 = startPt ?? v.startLocation
                    let p1 = CGPoint(
                        x: min(max(v.location.x, 0), frameSize.width),
                        y: min(max(v.location.y, 0), frameSize.height)
                    )
                    startPt = nil
                    endPt = nil
                    let tok = s.parameterEdits.begin()
                    s.applyStraightenLine(from: p0, to: p1)
                    _ = s.parameterEdits.complete(tok)
                }
        )
    }
}
