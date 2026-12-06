import AppKit
import CoreImage
import Darwin

@main
struct TourBoxAdapterTest {
    @MainActor
    static func main() async throws {
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        var checks = 0
        func check(_ condition: @autoclosure () -> Bool, _ name: String) {
            guard condition() else {
                FileHandle.standardError.write(Data("FAIL: \(name)\n".utf8))
                exit(1)
            }
            checks += 1
            print("PASS: \(name)")
            fflush(stdout)
        }
        func wait(_ condition: @escaping @MainActor () -> Bool) async throws {
            for _ in 0..<2000 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 10_000_000)
            }
            throw NSError(domain: "TourBoxAdapterTest", code: 1, userInfo: [NSLocalizedDescriptionKey: "async timeout"])
        }

        let tmpRoot = FileManager.default.temporaryDirectory.appendingPathComponent("phos-tourbox-test-\(UUID().uuidString)", isDirectory: true)
        let photoDir = tmpRoot.appendingPathComponent("photos", isDirectory: true)
        let exportDir = tmpRoot.appendingPathComponent("exports", isDirectory: true)
        let tourboxConfigURL = tmpRoot.appendingPathComponent("settings/tourbox.json")
        try FileManager.default.createDirectory(at: photoDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: exportDir, withIntermediateDirectories: true)
        let oldExportDir = UserDefaults.standard.string(forKey: ExportPaths.key)
        let oldLang = UserDefaults.standard.string(forKey: AppLanguage.defaultsKey)
        defer {
            if let oldExportDir { UserDefaults.standard.set(oldExportDir, forKey: ExportPaths.key) }
            else { UserDefaults.standard.removeObject(forKey: ExportPaths.key) }
            if let oldLang { AppLanguage.shared.select(oldLang) }
            else { AppLanguage.shared.select("system"); UserDefaults.standard.removeObject(forKey: AppLanguage.defaultsKey) }
            try? FileManager.default.removeItem(at: tmpRoot)
        }
        UserDefaults.standard.set(exportDir.path, forKey: ExportPaths.key)

        // 1. 硬件字节协议、数据包与应答帧过滤验证
        check(TourBoxHardware.unlockPacket == Data([0x55, 0x00, 0x07, 0x88, 0x94, 0x00, 0x1A, 0xFE]),
              "unlock packet matches 8-byte TourBox sequence")
        let hapticPacket = TourBoxHardware.buildConfigPacket(strength: .strong, speed: .medium)
        check(hapticPacket.count == 94 && hapticPacket.first == 0xB5 && hapticPacket.last == 0xFE && hapticPacket[4] == 0x09 && hapticPacket[92] == 0x09,
              "94-byte haptic config packet sets strength|speed bits accurately")
        let bleChunks = TourBoxHardware.bleConfigChunks(strength: .weak, speed: .slow)
        check(bleChunks.count == 5 && bleChunks.map(\.count) == [20, 20, 20, 20, 14] && Data(bleChunks.joined()) == TourBoxHardware.buildConfigPacket(strength: .weak, speed: .slow),
              "BLE config splits into five MTU chunks cleanly")

        for btn in TourBoxButton.allCases {
            check(TourBoxHardware.decodeByte(btn.pressByte) == .buttonDown(btn) &&
                  TourBoxHardware.decodeByte(btn.releaseByte) == .buttonUp(btn),
                  "decode button press/release bytes for \(btn.rawValue)")
        }
        for rot in TourBoxRotary.allCases {
            check(TourBoxHardware.decodeByte(rot.byteCode) == .rotary(rot) &&
                  TourBoxHardware.decodeByte(rot.byteCode | 0x80) == .rotaryStop(rot),
                  "decode rotary turn/stop bytes for \(rot.rawValue)")
        }

        let fake26ByteReply = Data([0x55, 0x00, 0x1A, 0x88, 0x94] + Array(repeating: UInt8(0x00), count: 20) + [0xFE])
        check(TourBoxProtocolFilter.isDeviceResponseFrame(fake26ByteReply),
              "26-byte response frame with trailing 0x00 bytes is rejected cleanly")
        check(!TourBoxProtocolFilter.isDeviceResponseFrame(Data([TourBoxButton.tall.pressByte])),
              "single 0x00 tall button press byte is not filtered out")

        // 1b. Max/MSP 50500 官方协议全 34 项映射与粘包/大端解码校验
        let expectedMaxButtons: [(TourBoxButton, UInt8, UInt8)] = [
            (.tall, 0, 128), (.side, 1, 129), (.top, 2, 130), (.short, 3, 131),
            (.scrollClick, 10, 138), (.dpadUp, 16, 144), (.dpadDown, 17, 145),
            (.dpadLeft, 18, 146), (.dpadRight, 19, 147), (.c1, 34, 162),
            (.c2, 35, 163), (.tour, 42, 170), (.knobClick, 55, 183), (.dialClick, 56, 184)
        ]
        let allMaxBtnsOK = expectedMaxButtons.allSatisfy { (btn, downCode, upCode) in
            TourBoxHardware.decodeMaxMSPByte(downCode) == .buttonDown(btn) &&
            TourBoxHardware.decodeMaxMSPByte(upCode) == .buttonUp(btn)
        }
        check(allMaxBtnsOK, "all 14 TourBox Max/MSP press/release decimal codes (28 values) decode accurately")

        let expectedMaxRotaries: [(TourBoxRotary, UInt8)] = [
            (.knobCW, 196), (.knobCCW, 132),
            (.scrollUp, 201), (.scrollDown, 137),
            (.dialCW, 207), (.dialCCW, 143)
        ]
        let allMaxRotOK = expectedMaxRotaries.allSatisfy { (rot, code) in
            TourBoxHardware.decodeMaxMSPByte(code) == .rotary(rot)
        }
        check(allMaxRotOK, "all 6 TourBox Max/MSP rotary codes (196/132/201/137/207/143) decode accurately")

        check(TourBoxMaxMSPDecoder.decodeChunk(Data([0x00])) == [TourBoxMaxMSPPacket(byte: 0x00, event: .buttonDown(.tall))] &&
              TourBoxMaxMSPDecoder.decodeChunk(Data([0x00, 0x00, 0x00, 0x02])) == [TourBoxMaxMSPPacket(byte: 0x02, event: .buttonDown(.top))] &&
              TourBoxMaxMSPDecoder.decodeChunk(Data([0x44, 0xC4])) == [TourBoxMaxMSPPacket(byte: 0xC4, event: .rotary(.knobCW))] &&
              TourBoxMaxMSPDecoder.decodeChunk(Data([0xC4, 0xC4])) == [
                  TourBoxMaxMSPPacket(byte: 0xC4, event: .rotary(.knobCW)),
                  TourBoxMaxMSPPacket(byte: 0xC4, event: .rotary(.knobCW))
              ],
              "TourBoxMaxMSPDecoder handles 1B, 4B big-endian, mixed tail byte, and coalesced rotary ticks accurately")

        // 2. 状态机纯逻辑验证：修饰键不误触、立刻拧先提交、双键容错、双击判定
        var emitted: [TourBoxActionResolution] = []
        let sm = TourBoxInputStateMachine(profile: TourBoxProfile.profile(for: .sheet1LR), scheduleTimer: false)
        sm.onAction = { emitted.append($0) }

        // 2a) 点按 长(tall) 放开后立刻拧 knobCW -> 先触发聚焦曝光，紧接着触发调整当前参数
        sm.handleByte(TourBoxButton.tall.pressByte)
        sm.handleByte(TourBoxButton.tall.releaseByte)
        check(emitted.isEmpty, "tall release defers briefly to distinguish double-tap")
        sm.handleByte(TourBoxRotary.knobCW.byteCode)
        check(emitted.count == 2 && emitted[0].actionID == "param.exposure.focus" && emitted[1].actionID == "activeParam.inc",
              "turning knob immediately after releasing tap flushes focus first then adjusts parameter")
        emitted.removeAll()

        // 2b) 双击 长(tall x2) -> 上一张照片
        sm.handleByte(TourBoxButton.tall.pressByte)
        sm.handleByte(TourBoxButton.tall.releaseByte)
        sm.handleByte(TourBoxButton.tall.pressByte)
        sm.handleByte(TourBoxButton.tall.releaseByte)
        check(emitted.count == 1 && emitted[0].actionID == "workflow.prevPhoto",
              "double-tap tall dispatches previous photo without single-tap firing")
        emitted.removeAll()

        // 2c) 按住 横(top) + 拧(knobCW) -> 对比度+，放开 横 不误触发选中色温
        sm.handleByte(TourBoxButton.top.pressByte)
        sm.handleByte(TourBoxRotary.knobCW.byteCode)
        sm.handleByte(TourBoxButton.top.releaseByte)
        check(emitted.count == 1 && emitted[0].actionID == "param.contrast.inc",
              "holding top while turning knob fires contrast+ and suppresses tap on release")
        emitted.removeAll()

        // 2d) 双键组合双向容错：长+短 与 短+长 都触发重置所有参数
        sm.handleByte(TourBoxButton.tall.pressByte)
        sm.handleByte(TourBoxButton.short.pressByte)
        sm.handleByte(TourBoxButton.short.releaseByte)
        sm.handleByte(TourBoxButton.tall.releaseByte)
        check(emitted.count == 1 && emitted[0].actionID == "workflow.resetAllParams",
              "reversed tall+short chord triggers resetAllParams without triggering tap fallbacks")
        emitted.removeAll()

        // 2e) reset() 清除卡键状态
        sm.handleByte(TourBoxButton.side.pressByte)
        sm.reset()
        sm.handleByte(TourBoxRotary.knobCW.byteCode)
        check(emitted.count == 1 && emitted[0].actionID == "activeParam.inc",
              "state machine reset clears stuck held modifiers")
        emitted.removeAll()

        // 3. 构建真实照片测试夹与 WorkspaceWindowModel
        for i in 1...2 {
            let img = CIImage(color: CIColor(red: i == 1 ? 0.35 : 0.6, green: 0.45, blue: 0.55, alpha: 1))
                .cropped(to: CGRect(x: 0, y: 0, width: 240, height: 180))
            let cg = Engine.ctx.createCGImage(img, from: img.extent)!
            let url = photoDir.appendingPathComponent("tourbox_\(i).png")
            let dest = CGImageDestinationCreateWithURL(url as CFURL, "public.png" as CFString, 1, nil)!
            CGImageDestinationAddImage(dest, cg, nil)
            check(CGImageDestinationFinalize(dest), "fixture image \(i) written")
        }

        let state = AppState()
        state.parameterNudge.commitDelayNanoseconds = 60_000_000
        let session = WorkspaceSessionState(persist: false)
        let model = WorkspaceWindowModel(state: state, session: session)
        let controller = TourBoxController(storageURL: tourboxConfigURL, loadSaved: false)
        controller.stateMachine.scheduleTimer = false
        controller.setOnlyWhenAppActive(false)
        controller.bindActiveWindowModel(model)

        state.openFolder(photoDir)
        try await wait { state.source != nil && state.items.count == 2 && !state.previewing }
        check(state.currentIndex == 0, "opened TourBox fixture folder at first photo")

        func sendBytes(_ bytes: [UInt8]) {
            for b in bytes {
                controller.stateMachine.handleByte(b)
            }
            controller.stateMachine.flushPendingTapIfNeeded()
        }

        // 4. 方案 1（用户 Sheet 1 LR 表格）逐项真实端到端操作验证
        let T = TourBoxButton.self
        let R = TourBoxRotary.self

        // 单击 长 -> 选中曝光 -> 拧 +
        state.activeParameterHighlighted = false
        sendBytes([T.tall.pressByte, T.tall.releaseByte])
        check(state.activeParameterID == "exposure" && state.activeParameterHighlighted, "Sheet 1 tall focuses exposure")
        sendBytes([R.knobCW.byteCode])
        check(abs(state.params.exposure - 0.10) < 1e-6, "Sheet 1 knob CW adjusts active exposure +0.10 EV")

        // 默认 转(dial)：无悬停时回落微调当前选中参数 (+0.02 EV)；悬停滑块时直接调节指向参数
        sendBytes([R.dialCW.byteCode])
        check(abs(state.params.exposure - 0.12) < 1e-6, "Sheet 1 dial CW falls back to fine-tuning active exposure +0.02 EV when not hovering")
        state.hoveredParameterID = "clarity"
        sendBytes([R.dialCW.byteCode])
        check(abs(state.params.clarity - 5.0) < 1e-6 && abs(state.params.exposure - 0.12) < 1e-6,
              "Sheet 1 dial CW adjusts hovered clarity slider (+5) without changing exposure")
        sendBytes([R.dialCCW.byteCode])
        check(abs(state.params.clarity) < 1e-6, "Sheet 1 dial CCW adjusts hovered clarity back to 0")
        state.hoveredParameterID = nil

        // 单击 横 -> 选中色温 -> 拧 +
        sendBytes([T.top.pressByte, T.top.releaseByte])
        check(state.activeParameterID == "temperature", "Sheet 1 top focuses temperature")
        sendBytes([R.knobCW.byteCode])
        check(abs(state.params.temperature - 5.0) < 1e-6, "Sheet 1 knob CW adjusts temperature +5")

        // 双击 横 -> 选中色调 -> 拧 +
        sendBytes([T.top.pressByte, T.top.releaseByte, T.top.pressByte, T.top.releaseByte])
        check(state.activeParameterID == "tint", "Sheet 1 double-top focuses tint")
        sendBytes([R.knobCW.byteCode])
        check(abs(state.params.tint - 5.0) < 1e-6, "Sheet 1 knob CW adjusts tint +5")

        // 单击 ↑ → ↓ ← 分别聚焦高光/白色/阴影/黑色，拧 + 调节
        sendBytes([T.dpadUp.pressByte, T.dpadUp.releaseByte, R.knobCW.byteCode])
        check(state.activeParameterID == "highlights" && abs(state.params.highlights - 5.0) < 1e-6, "Sheet 1 dpadUp focuses/adjusts highlights")
        sendBytes([T.dpadRight.pressByte, T.dpadRight.releaseByte, R.knobCW.byteCode])
        check(state.activeParameterID == "whites" && abs(state.params.whites - 5.0) < 1e-6, "Sheet 1 dpadRight focuses/adjusts whites")
        sendBytes([T.dpadDown.pressByte, T.dpadDown.releaseByte, R.knobCW.byteCode])
        check(state.activeParameterID == "shadows" && abs(state.params.shadows - 5.0) < 1e-6, "Sheet 1 dpadDown focuses/adjusts shadows")
        sendBytes([T.dpadLeft.pressByte, T.dpadLeft.releaseByte, R.knobCW.byteCode])
        check(state.activeParameterID == "blacks" && abs(state.params.blacks - 5.0) < 1e-6, "Sheet 1 dpadLeft focuses/adjusts blacks")

        // 按住 + 拧：横+拧对比度、长+拧降噪、短+拧旋转角度、侧+拧上下页
        sendBytes([T.top.pressByte, R.knobCW.byteCode, T.top.releaseByte])
        check(abs(state.params.contrast - 5.0) < 1e-6, "Sheet 1 top+knob adjusts contrast +5")
        sendBytes([T.tall.pressByte, R.knobCW.byteCode, T.tall.releaseByte])
        check(abs(state.params.denoise - 5.0) < 1e-6, "Sheet 1 tall+knob adjusts luminance denoise +5")
        sendBytes([T.short.pressByte, R.knobCW.byteCode, T.short.releaseByte])
        check(abs(state.params.straighten - 0.5) < 1e-6 && state.params.cropW < 1.0, "Sheet 1 short+knob adjusts straighten and auto-trims")

        // 双击 短 -> 重置裁切与几何
        sendBytes([T.short.pressByte, T.short.releaseByte, T.short.pressByte, T.short.releaseByte])
        check(abs(state.params.straighten) < 1e-6 && abs(state.params.cropW - 1.0) < 1e-6, "Sheet 1 double-short resets crop and straighten")

        // 按住 ↑ / → / ↓ / ← + 拧 -> 曲线高光 / 亮色调 / 阴影 / 暗色调
        sendBytes([T.dpadUp.pressByte, R.knobCW.byteCode, T.dpadUp.releaseByte])
        sendBytes([T.dpadRight.pressByte, R.knobCW.byteCode, T.dpadRight.releaseByte])
        sendBytes([T.dpadDown.pressByte, R.knobCW.byteCode, T.dpadDown.releaseByte])
        sendBytes([T.dpadLeft.pressByte, R.knobCW.byteCode, T.dpadLeft.releaseByte])
        check(abs(state.params.parametricCurve.highlights - 5.0) < 1e-6 &&
              abs(state.params.parametricCurve.lights - 5.0) < 1e-6 &&
              abs(state.params.parametricCurve.shadows - 5.0) < 1e-6 &&
              abs(state.params.parametricCurve.darks - 5.0) < 1e-6,
              "Sheet 1 dpad+knob adjusts all 4 parametric tone curve zones")

        // 按住 + 滚：鲜艳度、饱和度、颗粒、增减星级、纹理/清晰度/去朦胧/渐晕
        sendBytes([T.tall.pressByte, R.scrollUp.byteCode, T.tall.releaseByte])
        sendBytes([T.short.pressByte, R.scrollUp.byteCode, T.short.releaseByte])
        sendBytes([T.top.pressByte, R.scrollUp.byteCode, T.top.releaseByte])
        sendBytes([T.dpadUp.pressByte, R.scrollUp.byteCode, T.dpadUp.releaseByte])
        sendBytes([T.dpadRight.pressByte, R.scrollUp.byteCode, T.dpadRight.releaseByte])
        sendBytes([T.dpadDown.pressByte, R.scrollUp.byteCode, T.dpadDown.releaseByte])
        sendBytes([T.dpadLeft.pressByte, R.scrollUp.byteCode, T.dpadLeft.releaseByte])
        check(abs(state.params.vibrance - 5.0) < 1e-6 &&
              abs(state.params.saturation - 5.0) < 1e-6 &&
              abs(state.params.grain - 5.0) < 1e-6 &&
              abs(state.params.texture - 5.0) < 1e-6 &&
              abs(state.params.clarity - 5.0) < 1e-6 &&
              abs(state.params.dehaze - 5.0) < 1e-6 &&
              abs(state.params.vignette - 5.0) < 1e-6,
              "Sheet 1 hold+scroll adjusts vibrance, saturation, grain, texture, clarity, dehaze and vignette")

        // 滚按 / Tour + 单独滚 调整 HSL 通道
        sendBytes([T.scrollClick.pressByte, T.scrollClick.releaseByte])
        check(state.inspectorUI.hslBand == 1, "Sheet 1 scrollClick advances HSL band to Orange")
        sendBytes([T.tour.pressByte, T.tour.releaseByte])
        check(state.activeParameterID == "hslActiveSat", "Sheet 1 Tour cycles HSL channel to Sat")
        sendBytes([R.scrollUp.byteCode])
        check(abs(state.params.hsl[1].sat - 5.0) < 1e-6, "Sheet 1 standalone scroll adjusts active HSL orange saturation")

        // 侧+滚 星级，横+方向键 颜色标签 6/7/8/9
        sendBytes([T.side.pressByte, R.scrollUp.byteCode, T.side.releaseByte])
        check(state.items[0].rating == 1, "Sheet 1 side+scroll increments rating")
        sendBytes([T.top.pressByte, T.dpadUp.pressByte, T.dpadUp.releaseByte, T.top.releaseByte])
        check(state.items[0].colorLabel == .red, "Sheet 1 top+dpadUp sets Red label (6)")
        sendBytes([T.top.pressByte, T.dpadLeft.pressByte, T.dpadLeft.releaseByte, T.top.releaseByte])
        check(state.items[0].colorLabel == .yellow, "Sheet 1 top+dpadLeft sets Yellow label (7)")
        sendBytes([T.top.pressByte, T.dpadRight.pressByte, T.dpadRight.releaseByte, T.top.releaseByte])
        check(state.items[0].colorLabel == .green, "Sheet 1 top+dpadRight sets Green label (8)")
        sendBytes([T.top.pressByte, T.dpadDown.pressByte, T.dpadDown.releaseByte, T.top.releaseByte])
        check(state.items[0].colorLabel == .blue, "Sheet 1 top+dpadDown sets Blue label (9)")

        // c2 污点修复开关 + 侧+横 白平衡吸管 + 横+长 修改前 + 横+短 横竖裁切切换 + 短 裁剪开关
        sendBytes([T.c2.pressByte, T.c2.releaseByte])
        check(state.retouchActive, "Sheet 1 c2 toggles retouch tool")
        sendBytes([T.c2.pressByte, T.c2.releaseByte])
        check(!state.retouchActive, "Sheet 1 c2 toggles retouch tool back off")

        state.parameterNudge.flushPendingCommit()
        try await wait { !state.previewing }
        sendBytes([T.side.pressByte, T.top.pressByte, T.top.releaseByte, T.side.releaseByte])
        check(state.whiteBalancePicker, "Sheet 1 side+top toggles white balance picker")
        sendBytes([T.top.pressByte, T.tall.pressByte, T.tall.releaseByte, T.top.releaseByte])
        check(state.showBefore, "Sheet 1 top+tall toggles before/after preview")
        sendBytes([T.top.pressByte, T.tall.pressByte, T.tall.releaseByte, T.top.releaseByte])
        check(!state.showBefore, "Sheet 1 top+tall toggles before/after preview off")

        sendBytes([T.short.pressByte, T.short.releaseByte])
        check(state.cropMode, "Sheet 1 short enters crop mode")
        sendBytes([T.short.pressByte, T.short.releaseByte])
        check(!state.cropMode, "Sheet 1 short exits crop mode cleanly")

        // 复制 + 侧 下图 + 粘贴 + 长×2 上一张
        state.parameterNudge.flushPendingCommit()
        sendBytes([T.side.pressByte, T.tall.pressByte, T.tall.releaseByte, T.side.releaseByte])
        check(state.copiedParams != nil, "Sheet 1 side+tall copies adjustments")
        sendBytes([T.side.pressByte, T.side.releaseByte])
        try await wait { state.currentIndex == 1 && state.source != nil && !state.previewing }
        sendBytes([T.side.pressByte, T.short.pressByte, T.short.releaseByte, T.side.releaseByte])
        check(abs(state.params.exposure - 0.12) < 1e-6 && abs(state.params.contrast - 5.0) < 1e-6,
              "Sheet 1 side navigates next and side+short pastes adjustments")
        sendBytes([T.tall.pressByte, T.tall.releaseByte, T.tall.pressByte, T.tall.releaseByte])
        try await wait { state.currentIndex == 0 && state.source != nil && !state.previewing }
        check(state.currentIndex == 0, "Sheet 1 double-tall navigates back to first photo")

        // c1 撤销 + 预设 2 + 短+长 全部复位
        let preUndoContrast = state.params.contrast
        sendBytes([T.side.pressByte, R.knobCW.byteCode, T.side.releaseByte]) // 到第2张
        try await wait { state.currentIndex == 1 && state.source != nil && !state.previewing }
        sendBytes([T.tall.pressByte, T.c2.pressByte, T.c2.releaseByte, T.tall.releaseByte])
        check(state.params.mono, "Sheet 1 tall+c2 applies Preset 2 (Black & White)")
        sendBytes([T.c1.pressByte, T.c1.releaseByte])
        check(!state.params.mono && abs(state.params.contrast - preUndoContrast) < 1e-6, "Sheet 1 c1 undoes last edit cleanly")
        sendBytes([T.short.pressByte, T.tall.pressByte, T.tall.releaseByte, T.short.releaseByte])
        check(abs(state.params.exposure) < 1e-6 && abs(state.params.contrast) < 1e-6, "Sheet 1 short+tall resets all parameters")

        // 转按 -> 按上次设置快速导出
        state.parameterNudge.flushPendingCommit()
        try await wait { !state.previewing }
        sendBytes([T.dialClick.pressByte, T.dialClick.releaseByte])
        try await wait { !state.jobRunning }
        let exported = (try? FileManager.default.contentsOfDirectory(atPath: exportDir.path)) ?? []
        check(!exported.isEmpty && state.workflowError == nil, "Sheet 1 dialClick exports photo using last settings")

        // 5. 切换 Sheet 2（C1 表格方案）+ 持久化往返验证
        controller.setPreset(.sheet2C1)
        check(TourBoxController(storageURL: tourboxConfigURL, loadSaved: true).settings.presetKind == .sheet2C1,
              "TourBox preset persists to tourbox.json cleanly")
        controller.setOnlyWhenAppActive(false)

        sendBytes([T.c2.pressByte, T.c2.releaseByte])
        check(state.oneToOne, "Sheet 2 c2 toggles 1:1 magnifier")
        sendBytes([T.c2.pressByte, T.c2.releaseByte])

        sendBytes([R.dialCW.byteCode])
        check(abs(state.params.grain - 5.0) < 1e-6, "Sheet 2 standalone dial CW adjusts grain +5")
        sendBytes([T.top.pressByte, R.dialCW.byteCode, T.top.releaseByte])
        check(abs(state.params.grainSize - 0.65) < 1e-6, "Sheet 2 top+dial CW adjusts grainSize")
        sendBytes([T.dialClick.pressByte, R.dialCW.byteCode, T.dialClick.releaseByte])
        check(abs(state.params.grainRoughness - 0.55) < 1e-6, "Sheet 2 dialClick+dial CW adjusts grainRoughness")
        sendBytes([T.tall.pressByte, R.scrollUp.byteCode, T.tall.releaseByte])
        check(abs(state.params.exposure - 0.10) < 1e-6, "Sheet 2 tall+scroll Up adjusts exposure +0.10 EV")
        sendBytes([T.tall.pressByte, R.knobCW.byteCode, T.tall.releaseByte])
        check(abs(state.params.saturation - 5.0) < 1e-6, "Sheet 2 tall+knob CW adjusts saturation +5")
        sendBytes([T.side.pressByte, T.dpadRight.pressByte, T.dpadRight.releaseByte, T.side.releaseByte])
        check(state.activeParameterID == "sharpenDetail", "Sheet 2 side+dpadRight focuses sharpenDetail")

        // 5b. 可视化逐键改键、TourBoxSlotKey 覆盖、持久化与恢复表格默认
        controller.setPreset(.sheet1LR)
        let preOverrideBrush = state.brushRadius
        let preOverrideRating = state.current?.rating ?? 0
        controller.setSlotOverride(slotKey: TourBoxSlotKey.rotary(modifier: .side, wheel: .scroll), value: "brushSize")
        controller.setSlotOverride(slotKey: TourBoxSlotKey.single(.c1), value: "mask.selectSubject")
        sendBytes([T.side.pressByte, R.scrollUp.byteCode, T.side.releaseByte])
        check(state.brushRadius > preOverrideBrush && (state.current?.rating ?? 0) == preOverrideRating,
              "custom rotary override maps side+scroll to brushSize instead of star rating")

        let maskCountBefore = state.params.masks.count
        sendBytes([T.c1.pressByte, T.c1.releaseByte])
        check(state.params.masks.count == maskCountBefore + 1 &&
              state.params.masks.last?.kind == .subject &&
              state.inspectorUI.category == .masks,
              "custom single override maps c1 to mask.selectSubject and creates subject mask")

        let reloadedCustom = TourBoxController(storageURL: tourboxConfigURL, loadSaved: true)
        check(reloadedCustom.settings.customOverrides[TourBoxSlotKey.single(.c1)] == "mask.selectSubject" &&
              reloadedCustom.settings.customOverrides[TourBoxSlotKey.rotary(modifier: .side, wheel: .scroll)] == "brushSize" &&
              reloadedCustom.stateMachine.profile.singleClicks[.c1] == "mask.selectSubject",
              "custom TourBox overrides persist and reload cleanly from tourbox.json")

        controller.clearAllOverrides()
        check(controller.settings.customOverrides.isEmpty, "clearAllOverrides clears all custom overrides")
        sendBytes([T.side.pressByte, R.scrollUp.byteCode, T.side.releaseByte])
        check((state.current?.rating ?? 0) == preOverrideRating + 1,
              "clearing overrides restores Sheet 1 default side+scroll rating behavior")

        // 5c. 7 项高频蒙版内置动作全覆盖验证
        check(model.dispatchShortcutAction("mask.selectSky") && state.params.masks.last?.kind == .sky,
              "mask.selectSky creates sky mask")
        if let selMask = state.selectedMask,
           let maskObj = state.params.masks.first(where: { $0.id == selMask }) {
            let wasInverted = maskObj.inverted
            check(model.dispatchShortcutAction("mask.toggleInvert") &&
                  state.params.masks.first(where: { $0.id == selMask })?.inverted == !wasInverted,
                  "mask.toggleInvert flips selected mask inversion")
        } else {
            check(false, "selectedMask present after mask.selectSky")
        }
        let wasOverlay = state.showMaskOverlay
        check(model.dispatchShortcutAction("mask.toggleOverlay") && state.showMaskOverlay == !wasOverlay,
              "mask.toggleOverlay toggles red mask overlay")
        check(model.dispatchShortcutAction("mask.addLinearGradient") && state.maskDrawingKind == .linear,
              "mask.addLinearGradient enters linear gradient drawing mode")
        state.cancelMaskDrawing()
        check(model.dispatchShortcutAction("mask.addRadialGradient") && state.maskDrawingKind == .radial,
              "mask.addRadialGradient enters radial gradient drawing mode")
        state.cancelMaskDrawing()
        check(model.dispatchShortcutAction("mask.addBrush") && state.maskTool == .paint,
              "mask.addBrush activates local paint brush tool")
        state.maskTool = .position

        // 5d. TourBox 官方控制台 Max/MSP TCP 50500 回环联调测试（真实 POSIX socket 收发与重连）
        func connectLoopbackClient(port: UInt16) -> Int32 {
            let clientFD = Darwin.socket(AF_INET, SOCK_STREAM, 0)
            guard clientFD >= 0 else { return -1 }
            var yes: Int32 = 1
            _ = setsockopt(clientFD, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
            var addr = sockaddr_in()
            addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = port.bigEndian
            addr.sin_addr = in_addr(s_addr: UInt32(0x7F000001).bigEndian)
            let res = withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(clientFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            if res != 0 {
                Darwin.close(clientFD)
                return -1
            }
            return clientFD
        }
        func sendTCPBytes(_ clientFD: Int32, _ bytes: [UInt8]) -> Bool {
            bytes.withUnsafeBytes { raw in
                guard let base = raw.baseAddress else { return false }
                return Darwin.write(clientFD, base, bytes.count) == bytes.count
            }
        }

        controller.setPreset(.sheet1LR)
        controller.startConsoleBridge(port: 0)
        try await wait { controller.activeBridgePort > 0 && controller.connectionState == .bridgeListening(port: controller.activeBridgePort) }
        let bridgePort = controller.activeBridgePort
        check(bridgePort > 0, "TCP Console Bridge binds loopback port and transitions to bridgeListening")

        let tcpClient1 = connectLoopbackClient(port: bridgePort)
        check(tcpClient1 >= 0, "POSIX loopback client connects to Console Bridge")
        try await wait {
            if case .connectedBridge(port: bridgePort, _) = controller.connectionState { return true }
            return false
        }
        check(controller.connectionState.isConnected, "Console Bridge reports connectedBridge on accept")

        // Tall press (0) -> release (128) -> Knob CW (196): should focus exposure & adjust +0.10 EV
        let baseTCPExp = state.params.exposure
        check(sendTCPBytes(tcpClient1, [0x00]), "TCP send Tall press")
        try? await Task.sleep(nanoseconds: 15_000_000)
        check(sendTCPBytes(tcpClient1, [0x80]), "TCP send Tall release")
        try? await Task.sleep(nanoseconds: 15_000_000)
        check(sendTCPBytes(tcpClient1, [196]), "TCP send Max/MSP Knob CW (196)")
        try await wait { abs(state.params.exposure - (baseTCPExp + 0.10)) < 1e-6 }
        check(abs(state.params.exposure - (baseTCPExp + 0.10)) < 1e-6,
              "Max/MSP TCP bridge Tall + Knob CW (196) adjusts exposure +0.10 EV")

        // 4-byte padded frame [0x00, 0x00, 0x00, 207] (Dial CW = 207) while hovering clarity
        let baseClarity = state.params.clarity
        state.hoveredParameterID = "clarity"
        check(sendTCPBytes(tcpClient1, [0x00, 0x00, 0x00, 207]), "TCP send 4-byte padded Dial CW (207)")
        try await wait { abs(state.params.clarity - (baseClarity + 5.0)) < 1e-6 }
        check(abs(state.params.clarity - (baseClarity + 5.0)) < 1e-6,
              "Max/MSP 4-byte big-endian frame [0,0,0,207] adjusts hovered clarity without triggering Tall press")
        state.hoveredParameterID = nil

        // Hold Top (2) + Knob CW (196) + release Top (130) -> contrast +5
        let baseContrast = state.params.contrast
        check(sendTCPBytes(tcpClient1, [2]), "TCP send Top press (2)")
        try? await Task.sleep(nanoseconds: 15_000_000)
        check(sendTCPBytes(tcpClient1, [196]), "TCP send Knob CW (196) while holding Top")
        try? await Task.sleep(nanoseconds: 15_000_000)
        check(sendTCPBytes(tcpClient1, [130]), "TCP send Top release (130)")
        try await wait { abs(state.params.contrast - (baseContrast + 5.0)) < 1e-6 }
        check(abs(state.params.contrast - (baseContrast + 5.0)) < 1e-6,
              "Max/MSP TCP bridge hold Top + Knob CW adjusts contrast +5 without tap misfire")

        // Client disconnect -> returns smoothly to bridgeListening & supports reconnection
        Darwin.close(tcpClient1)
        try await wait { controller.connectionState == .bridgeListening(port: bridgePort) }
        check(controller.connectionState == .bridgeListening(port: bridgePort),
              "closing TCP bridge client cleanly returns state to bridgeListening")

        let tcpClient2 = connectLoopbackClient(port: bridgePort)
        check(tcpClient2 >= 0, "second TCP client reconnects to Console Bridge cleanly")
        try await wait {
            if case .connectedBridge(port: bridgePort, _) = controller.connectionState { return true }
            return false
        }
        let preReconnContrast = state.params.contrast
        check(sendTCPBytes(tcpClient2, [0x00, 0x80]), "select Tall focus (via tail byte) or focus exposure first")
        _ = sendTCPBytes(tcpClient2, [2])
        try? await Task.sleep(nanoseconds: 15_000_000)
        _ = sendTCPBytes(tcpClient2, [196])
        try? await Task.sleep(nanoseconds: 15_000_000)
        _ = sendTCPBytes(tcpClient2, [130])
        try await wait { abs(state.params.contrast - (preReconnContrast + 5.0)) < 1e-6 }
        check(abs(state.params.contrast - (preReconnContrast + 5.0)) < 1e-6,
              "reconnected TCP bridge client continues adjusting parameters accurately")
        Darwin.close(tcpClient2)
        controller.stopConsoleBridge()
        try await wait { controller.connectionState == .disconnected && controller.activeBridgePort == 0 }
        check(controller.connectionState == .disconnected, "stopConsoleBridge closes listener and resets state")
        state.parameterNudge.flushPendingCommit()

        // 6. 残留在搜索框焦点下，TourBox 仍应直接接管并清除冲突文本焦点
        let window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 800, height: 600), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let field = NSTextField(string: "test")
        window.contentView?.addSubview(field)
        window.makeFirstResponder(field)
        model.window = window
        let wasBefore = state.showBefore
        let bypassed = model.dispatchShortcutAction("workflow.beforeOriginal", bypassTextInputGuard: true)
        check(bypassed && state.showBefore == !wasBefore, "TourBox peripheral dispatch bypasses lingering text-field focus guard")
        window.makeFirstResponder(nil)
        window.orderOut(nil)
        window.contentView = nil
        window.close()
        model.window = nil

        // 验证前台安全保护开关：后台未激活时仅记录信号监视，不误改照片
        controller.setOnlyWhenAppActive(true)
        let expBeforeGuard = state.params.exposure
        sendBytes([T.tall.pressByte, R.scrollUp.byteCode, T.tall.releaseByte])
        check(!NSApp.isActive && abs(state.params.exposure - expBeforeGuard) < 1e-9 && !controller.lastSignalText.isEmpty,
              "onlyWhenAppActive guards against modifying edits when Phos is backgrounded")

        // 7. 兼容用户 TourBox Console 侧键 (⌘→ / ⌘←) 切换照片
        let navRoot = WorkspaceRootView(model: model)
        let navWindow = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 1000, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
        navWindow.isReleasedWhenClosed = false
        navWindow.contentView = navRoot
        navWindow.makeKeyAndOrderFront(nil)
        navRoot.layoutSubtreeIfNeeded()
        state.parameterNudge.flushPendingCommit()
        let cmdLeft = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: navWindow.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.left)!
        let cmdRight = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: .command, timestamp: 0, windowNumber: navWindow.windowNumber, context: nil, characters: "", charactersIgnoringModifiers: "", isARepeat: false, keyCode: ShortcutKeyBinding.ANSI.right)!
        check(state.currentIndex == 1 && navRoot.handleKeyDown(cmdLeft), "Cmd+Left handled cleanly by WorkspaceRootView")
        try await wait { state.currentIndex == 0 && state.source != nil && !state.previewing }
        check(navRoot.handleKeyDown(cmdRight), "Cmd+Right handled cleanly by WorkspaceRootView")
        try await wait { state.currentIndex == 1 && state.source != nil && !state.previewing }
        navWindow.makeFirstResponder(nil)
        navWindow.orderOut(nil)
        navWindow.contentView = nil
        navWindow.close()
        model.window = nil

        // 7. 双语本地化完整检查
        AppLanguage.shared.select("en")
        let presetsTranslated = TourBoxPresetKind.allCases.allSatisfy { L10n.tr($0.title) != $0.title }
        let hapticsTranslated = TourBoxHapticStrength.allCases.allSatisfy { L10n.tr($0.title) != $0.title }
            && TourBoxHapticSpeed.allCases.allSatisfy { L10n.tr($0.title) != $0.title }
        let statesTranslated = ![
            TourBoxConnectionState.disconnected,
            .connecting("TourBox"),
            .bridgeListening(port: 50500),
            .connectedBridge(port: 50500, peer: "127.0.0.1"),
            .connectedUSB(port: "cu.usbmodem1", product: "TourBox"),
            .connectedBLE(name: "TourBox")
        ].contains { stateObj in L10n.tr(stateObj.summaryText).unicodeScalars.contains { (0x4e00...0x9fff).contains($0.value) } }
        let pairTargetsTranslated = TourBoxRotaryPairCodec.allSpecialTargets.allSatisfy { item in
            let tr = TourBoxRotaryPairCodec.localizedSummary(encoded: item.value)
            return tr != item.title && !tr.unicodeScalars.contains { (0x4e00...0x9fff).contains($0.value) }
        }
        let allCatalogTranslated = ShortcutActionCatalog.all.allSatisfy { action in
            !action.localizedTitle.unicodeScalars.contains { (0x4e00...0x9fff).contains($0.value) } &&
            !action.localizedSubtitle.unicodeScalars.contains { (0x4e00...0x9fff).contains($0.value) }
        }
        check(presetsTranslated && hapticsTranslated && statesTranslated && pairTargetsTranslated && allCatalogTranslated,
              "all TourBox presets, rotary pair targets, haptics, connection states and expanded catalog items translate cleanly to English")
        AppLanguage.shared.select("zh-Hans")

        state.parameterNudge.flushPendingCommit()
        try await wait { !state.previewing }
        state.finishWindowWork()
        print("ALL TOURBOX ADAPTER TESTS PASSED: \(checks) checks")
    }
}
