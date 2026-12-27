import CoreImage
import SwiftUI

/// Keep the trained JSON vocabulary unchanged. Native operations are applied once,
/// before any remaining clauses are sent to the model.
struct QwenRoute {
    var params: EditParams
    var labels = [String]()
    var remaining = [String]()
    var prompt: String { remaining.joined(separator: "，") }

    @MainActor init(_ instruction: String, base: EditParams, cropEnabled: Bool) {
        params = base
        let noMasks = ["不要新增蒙版","不加蒙版","不用蒙版","不要蒙版"].contains(where: instruction.contains)
        let clauses = instruction.replacingOccurrences(of: "然后|同时|并且|并(?=提亮|压暗|磨皮|优化|调整|去掉|让|把)| and ", with: "，", options:.regularExpression)
        for clause in clauses.components(separatedBy: CharacterSet(charactersIn: "，,。；;！\n")) {
            let original = clause.trimmingCharacters(in: .whitespacesAndNewlines)
            let t = original.lowercased()
            if t.isEmpty { continue }
            func has(_ keys: String...) -> Bool { keys.contains(where: t.contains) }
            if has("不要","不必","别动","别用","不修改","不需要","不调整","不磨皮","不裁切","不改变","不变","不加","不动","无需","禁止","don't ","do not ") ||
                ["别","保持","保留","避免","no "].contains(where: t.hasPrefix) {
                remaining.append(original)
                continue
            }
            if PhotoAIService.shouldAttemptCrop(t), !has("曝光","色调","暖","亮","暗","肤色","天空","对比","饱和","风格","磨皮") {
                if !cropEnabled { labels.append("已跳过裁切") }
                continue
            }
            // Preserve explicit tool/value constraints for protocol validation.
            if has("hsl","曲线","分级","设置为","设为","调至","调到"," ev") {
                remaining.append(original)
                continue
            }
            switch t {
            case "再暖一点","暖一点","再暖一些","warmer":
                params.temperature = min(100, params.temperature + 5)
                labels.append("色温 +5")
            case "暗部再拉一点","提亮暗部","暗部再亮一点":
                params.shadows = min(100, params.shadows + 10)
                labels.append("阴影 +10")
            case "去掉颗粒","移除颗粒","去除颗粒","remove grain":
                params.grain = 0
                labels.append("颗粒归零")
            default:
                var handled = false
                if has("磨皮","smooth skin","skin smoothing") {
                    params.portrait.enabled = true
                    params.portrait.smooth = min(100, params.portrait.smooth + (has("轻","自然") ? 15 : 25))
                    labels.append("磨皮")
                    handled = true
                }
                if !noMasks {
                    let dark = has("压","变暗","降低亮度","加深","darken")
                    let light = has("亮","提光","brighten")
                    if has("天空","蓝天","sky") {
                        var a = LocalAdjust()
                        a.highlights = light ? 12 : -18
                        a.exposure = dark ? -0.25 : (light ? 0.2 : 0)
                        a.temperature = has("暖") ? 8 : (has("蓝","冷","blue") ? -10 : 0)
                        a.saturation = has("淡","降饱和") ? -10 : 8
                        add(.sky, a)
                        handled = true
                    }
                    if has("肤色","皮肤","skin tone") {
                        var a = LocalAdjust()
                        a.exposure = dark ? -0.12 : (light ? 0.22 : 0.08)
                        a.temperature = has("冷","去黄","偏黄") ? -6 : 4
                        a.saturation = has("红润") ? 5 : -5
                        add(.faceSkin, a)
                        handled = true
                    }
                    if has("亮眼","亮眸","眼睛","双眼","brighten eyes") && !has("更亮眼","很亮眼") {
                        var a = LocalAdjust()
                        a.exposure = dark ? -0.15 : 0.2
                        a.clarity = 9
                        add(.eyes, a)
                        handled = true
                    }
                    if has("白牙","牙齿","洁牙","whiten teeth") {
                        var a = LocalAdjust()
                        a.saturation = -22
                        a.exposure = 0.14
                        add(.teeth, a)
                        handled = true
                    }
                }
                if !handled { remaining.append(original) }
            }
        }
    }

    private mutating func add(_ kind: MaskKind, _ adjustment: LocalAdjust) {
        var m = Mask()
        m.kind = kind
        m.name = "AI · " + kind.label
        m.adjust = adjustment
        params.masks.append(m)
        labels.append(kind.label)
    }
}

struct QwenDiagnostics {
    let white, black, cast: Double
    var score: Double { max(0, white - 0.025) + max(0, black - 0.045) + cast }
    var summary: String {
        String(format: L10n.tr("过曝 %.1f%% · 死黑 %.1f%% · 肤色偏移 %.3f"), white * 100, black * 100, cast)
    }

    static func measure(_ cg: CGImage) -> Self {
        let src = CIImage(cgImage: cg)
        let scale = min(1, 320 / max(src.extent.width, src.extent.height))
        let image = src.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let w = Int(image.extent.width), h = Int(image.extent.height)
        let bounds = CGRect(x: 0, y: 0, width: w, height: h)
        func pixels(_ ci: CIImage) -> [UInt8] {
            var data = [UInt8](repeating: 0, count: w*h*4)
            Engine.ctx.render(ci, toBitmap: &data, rowBytes: w*4, bounds: bounds, format: .RGBA8, colorSpace: Engine.srgb)
            return data
        }
        var mask = Mask()
        mask.kind = .faceSkin
        mask.refineEdges = false

        let skin = Engine.maskImage(for: mask, extent: bounds, analyzed: image).map(pixels)
        let rgb = pixels(image)
        var high = 0, low = 0, count = 0
        var red = 0.0, blue = 0.0
        for i in stride(from: 0, to: rgb.count, by: 4) {
            let r = Int(rgb[i]), g = Int(rgb[i+1]), b = Int(rgb[i+2])
            if min(r,g,b) >= 250 { high += 1 }
            if max(r,g,b) <= 5 { low += 1 }
            if let skin, skin[i] > 150, g > 32, g < 235 {
                red += Double(r-g) / 255
                blue += Double(b-g) / 255
                count += 1
            }
        }
        let n = Double(max(1,w*h))
        // Broad chroma bounds, ignoring very small or absent face selections.
        let dr = red / Double(max(1,count)), db = blue / Double(max(1,count))
        let cast = count < 64 ? 0 : max(0, -dr-0.05, dr-0.33, db-0.08, -db-0.28)
        return Self(white: Double(high)/n, black: Double(low)/n, cast: cast)
    }
}

struct QwenControls: View {
    @ObservedObject var state: AppState
    @ObservedObject var editor: PhotoAIEditor
    @Binding var instruction: String
    let autoCrop: Bool
    let apply: () -> Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 5) {
                    ForEach(["暗部再拉一点","再暖一点","去掉颗粒","天空更蓝","自然肤色","轻微磨皮","亮眼","白牙","优化构图"], id: \.self) { text in
                        Button {
                            instruction = text
                            editor.generate(state:state,instruction:text,autoCrop:autoCrop)
                        } label: {
                            Text(L10n.tr(text))
                                .font(.system(size: 11, weight: .medium))
                                .lineLimit(1)
                                .padding(.horizontal, 9)
                                .padding(.vertical, 3.5)
                                .workspaceGlassChip(selected: false, capsule: true, compact: true)
                        }
                        .buttonStyle(WorkspacePlainButtonStyle())
                        .disabled(state.source == nil || state.syncRunning || (text == "优化构图" && !autoCrop))
                    }
                }
            }
            if !editor.turns.isEmpty {
                HStack {
                    Text(L10n.tr("强度"))
                    Slider(value:Binding(get:{ editor.strength },set:editor.setStrength),in:0...1.5,step:0.01)
                    Text("\(Int((editor.strength*100).rounded()))%").monospacedDigit().frame(width:40)
                    Button(L10n.tr(editor.comparing ? "看效果" : "看原图")) { editor.comparing.toggle() }
                }
                HStack {
                    Menu(String(format:L10n.tr("第 %d 轮"),editor.turns.count)) {
                        ForEach(editor.turns.indices, id: \.self) { i in
                            let turn = editor.turns[i]
                            Button("\(i+1) · \(turn.instruction) — \(turn.summary)") { instruction = turn.instruction }
                        }
                    }.fixedSize()
                    Button(L10n.tr("回退一轮")) { editor.back() }
                }
                if let photo = state.current, !state.selectedPhotos.isEmpty,
                   let candidate = editor.candidate, candidate != state.params {
                    let targets = state.aiBatchTargets(excludingReferenceURL:photo.url, excludingReferenceCopyID:photo.virtualCopyID)
                    if !targets.isEmpty {
                        Button(String(format:L10n.tr("应用主图并统色所选 %d 张"),targets.count)) {
                            guard state.current?.id == photo.id, editor.photoID == photo.id,
                                  editor.base == state.params, apply() else { return }
                            state.startBatchAIMatch(referenceURL:photo.url,referenceCopyID:photo.virtualCopyID,
                                                    targets:targets,referenceParams:candidate)
                        }
                        .disabled(state.jobRunning || state.batchTask != nil || state.autoRunning || state.cropSession != nil || state.editingLocked || editor.comparing)
                    }
                }
            }
        }
        .controlSize(.small).font(.system(size:11)).disabled(editor.busy)
        .onChange(of: editor.turns.count) { old, new in
            if new > old { instruction = "" }
        }
    }
}
