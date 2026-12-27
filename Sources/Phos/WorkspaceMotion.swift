import AppKit
import SwiftUI

/// 全局唯一动效基元层。
///
/// UI-Design-Guide 第 7 节规定的曲线在此收敛为命名族：全仓不再允许出现裸
/// `.spring(...)` / `.easeOut(...)` / `.easeInOut(...)` / `NSAnimationContext.duration`。
/// 数值全部取自既有实现（未新造任何数值），保证手感与规范完全一致。
///
/// 强制约定：
/// 1. 任何动效必须经本文件发起，曲线与时长不得就地书写。
/// 2. 降级一律读 `\.workspaceAccessibility`（含 QA 强制模式），
///    **不要**直接读 `NSWorkspace.shared.accessibilityDisplayShouldReduceMotion`——
///    后者不随 QA 开关变化，会导致测试行为与生产行为分叉。
/// 3. 只动画 `transform` 与 `opacity`，**不动画布局**（60fps 硬规则）。
enum WorkspaceMotion {

    // MARK: - Spring 族

    enum Spring {
        /// 按压回弹 —— WorkspaceControls.swift
        static let press = SwiftUI.Animation.spring(response: 0.24, dampingFraction: 0.80)
        /// 悬停微放大 —— WorkspaceControls.swift
        static let hover = SwiftUI.Animation.spring(response: 0.26, dampingFraction: 0.80)
        /// 悬停抬起阴影 —— BridgeWorkspaceViews.swift / MultiViewCanvas.swift
        ///
        /// 阴影比缩放更吃延迟：它必须在鼠标停下之前就「到位」，
        /// 否则抬起的动作看起来是慢半拍的余波，而不是悬停的直接回应。
        /// 0.16s 的响应比 hover 缩放快一档，但保留一点弹簧的缓冲。
        static let hoverShadow = SwiftUI.Animation.spring(response: 0.16, dampingFraction: 0.86)
        /// 滑杆手柄激活 —— Views.swift
        static let thumb = SwiftUI.Animation.spring(response: 0.18, dampingFraction: 0.80)
        /// 分段器 / 芯片选中 —— WorkspaceGlassStyles.swift
        static let select = SwiftUI.Animation.spring(response: 0.30, dampingFraction: 0.82)
        /// 分类标签切换 —— Inspector.swift / InteractiveManualView.swift
        static let tab = SwiftUI.Animation.spring(response: 0.34, dampingFraction: 0.82)
        /// 面板 / 检视器整组切换 —— Inspector.swift
        static let panel = SwiftUI.Animation.spring(response: 0.36, dampingFraction: 0.82)
    }

    // MARK: - 线性时长（仅用于 opacity 交叉淡入与滚动定位）

    enum Duration {
        static let micro    = 0.12   // 悬停 / 淡入
        static let hoverFeedback = 0.10  // 悬停底色 —— 必须比 micro 还快（见 hoverFade）
        static let brief    = 0.16   // 状态切换 / 面板显隐
        static let standard = 0.24   // 内容呈现
        static let scroll   = 0.18   // 滚动定位
        static let skeletonSweep = 1.1  // 骨架扫光（shimmer）单程周期
    }

    // MARK: - 缩放比例（收敛 1.015 / 1.018 / 1.03 / 1.06 四处不一致）

    enum Scale {
        /// 卡片 / 列表项悬停
        static let hoverSubtle   = 1.015
        /// 按钮悬停
        static let hoverControl  = 1.018
        /// 工具按钮悬停（AppKit 壳层）
        static let hoverTool     = 1.04
        /// 按钮按压
        static let pressControl  = 0.97
        /// 列表项悬停
        static let hoverListItem = 1.03
    }

    // MARK: - 统一入口

    /// 位移型动效。reduceMotion 时返回 nil —— 瞬时到终值。
    static func displace(options: WorkspaceAccessibilityOptions) -> Animation? {
        guard !options.reduceMotion else { return nil }
        return Spring.panel
    }

    /// 缩放型动效。reduceMotion 时返回 nil —— 瞬时到终值。
    static func scale(options: WorkspaceAccessibilityOptions) -> Animation? {
        guard !options.reduceMotion else { return nil }
        return Spring.hover
    }

    /// 淡入淡出型动效。**即使 reduceMotion 也保留**，但缩短到接近瞬时：
    /// Apple 官方行为中交叉淡入属于信息性过渡，不是装饰动效；
    /// 完全砍掉反而会让「视图换了」这件事变得无法察觉。
    static func fade(options: WorkspaceAccessibilityOptions) -> Animation {
        options.reduceMotion
            ? .easeOut(duration: Duration.micro)
            : .easeOut(duration: Duration.standard)
    }

    /// 悬停反馈动效。悬停是**即时性**反馈 —— 鼠标移到哪儿，那儿要立刻亮起来。
    ///
    /// 用 fade（0.24s）的后果是：鼠标扫过一列侧栏行时，
    /// 高亮总是慢半拍才跟上，读起来像「粘滞」。
    /// Apple 的悬停反馈在 0.1s 上下就完成了 —— 快到几乎察觉不到过程，
    /// 但慢到足以让眼睛找到目标。这里取 0.10s。
    static func hoverFade(options: WorkspaceAccessibilityOptions) -> Animation {
        options.reduceMotion
            ? .easeOut(duration: Duration.micro)
            : .easeOut(duration: Duration.hoverFeedback)
    }

    /// 状态语义动效。reduceMotion 时返回 nil —— 调用方应改用静态符号。
    static func symbolEffect(_ effect: any SymbolEffect, options: WorkspaceAccessibilityOptions) -> (any SymbolEffect)? {
        options.reduceMotion ? nil : effect
    }

    /// 滚动定位动效。滚动是功能性反馈（帮助定位目标），reduceMotion 下保留但缩短。
    static func scroll(options: WorkspaceAccessibilityOptions) -> Animation {
        options.reduceMotion
            ? .easeOut(duration: Duration.micro)
            : .easeOut(duration: Duration.scroll)
    }

    /// 加载骨架的呼吸动效：无限循环、往返。
    ///
    /// Apple 的「加载中」是低调的微光呼吸，不是转圈。reduceMotion 下返回 nil，
    /// 调用方应退化为静态占位。
    ///
    /// 用 easeInOut 而不是 spring：弹簧带过冲，循环播放时会一格一格地「弹」，
    /// 读起来很躁躁的。呼吸要的是匀滑往返。
    static func skeletonPulse(options: WorkspaceAccessibilityOptions) -> Animation? {
        guard !options.reduceMotion else { return nil }
        return .easeInOut(duration: Duration.standard * 1.6).repeatForever(autoreverses: true)
    }

    /// 骨架扫光的往复动画（横向高光带）。与 `skeletonPulse` 同源，
    /// 但方向性更强 —— Apple 的 shimmer 是「一道光扫过」，不是「整块呼吸」。
    ///
    /// 注意：这是给 `phaseAnimator` 用的**单程**曲线。
    /// phaseAnimator 自己负责在相位之间往复循环，
    /// 再叠一层 repeatForever 会让循环节奏错乱。
    ///
    /// reduceMotion 下返回 nil：调用方应退化为静态占位。
    static func skeletonSweepAnimation(options: WorkspaceAccessibilityOptions) -> Animation? {
        guard !options.reduceMotion else { return nil }
        return .easeInOut(duration: Duration.skeletonSweep)
    }

    // MARK: - AppKit 侧对应物（与 SwiftUI 同源）

    /// AppKit 动画上下文。返回 nil 表示应瞬时生效（reduceMotion）。
    static func appKitContext(options: WorkspaceAccessibilityOptions) -> NSAnimationContext? {
        guard !options.reduceMotion else { return nil }
        let ctx = NSAnimationContext()
        ctx.duration = Duration.brief
        ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
        return ctx
    }

    /// AppKit 侧 easeOut 定时函数，供 CAAnimation 使用。
    static var appKitEaseOut: CAMediaTimingFunction { CAMediaTimingFunction(name: .easeOut) }

    /// AppKit 侧 easeInEaseOut 定时函数。胶囊「鼓胀」这类首尾对称的运动用它。
    static var appKitEaseInEaseOut: CAMediaTimingFunction { CAMediaTimingFunction(name: .easeInEaseOut) }

    /// Dock 形变过渡时长，与 DockTransitionMath.duration 保持一致。
    static let dockDuration: CFTimeInterval = 0.34

    /// 一帧超过该时长即视为掉帧（60Hz 下约 16.7ms，留出余量）。
    ///
    /// 放在这里而不是帧率采样器里，是因为「什么算掉帧」是动效基元的一部分：
    /// 它决定了一次交互在视觉上是否算「顺滑」，与具体曲线族同源。
    static let droppedFrameThreshold: CFTimeInterval = 1.0 / 50.0

    /// AppKit 侧弹簧形变的物理参数（用于 `CASpringAnimation`）。
    ///
    /// CASpringAnimation 用的是质量/刚度/阻尼而不是时长，所以 SwiftUI 侧的
    /// `Spring` 族无法直接复用。把这两组参数放在同一处，是为了让「弹簧手感」
    /// 在两个渲染层上是同一套语言，而不是两处各自调出来的。
    struct SpringPhysics {
        let mass: CGFloat
        let stiffness: CGFloat
        let damping: CGFloat

        /// 模式切换器胶囊位移的弹簧参数（沿用既有数值，未改手感）。
        static let travel = SpringPhysics(mass: 1, stiffness: 420, damping: 32)
        /// 胶囊位移中途的「鼓胀」幅度与时长。
        static let swellPeak: CGFloat = 1.12
        static let swellDuration: CFTimeInterval = 0.42
    }
}

// MARK: - 符号语义动效（Apple 官方用法分类）

/// Phos 的状态符号语义动效分类。
///
/// Apple 官方用法：`symbolEffect` 表达**状态语义**，不是装饰。
/// - 离散状态变化（勾选、已标记、已导出）→ `.bounce`（一次性，触发于值变化）
/// - 持续进行中（同步、导出、AI 推理）→ `.pulse`（循环）
/// - 符号首次绘制（新增项出现）→ `.drawOn`
extension WorkspaceMotion {

    /// 离散状态达成时的语义动效（如勾选框、星标变为已标记）。
    /// 用 `value:` 版本，值变化时触发一次。
    static func stateAchieved(options: WorkspaceAccessibilityOptions) -> BounceSymbolEffect? {
        options.reduceMotion ? nil : .bounce
    }

    /// 持续进行中的语义动效（同步 / 导出 / AI 推理 / 渲染）。
    static func inProgress(options: WorkspaceAccessibilityOptions) -> PulseSymbolEffect? {
        options.reduceMotion ? nil : .pulse
    }

    /// 符号首次绘制（新增项出现）。需要 macOS 26。
    @available(macOS 26.0, *)
    static func drawnOn(options: WorkspaceAccessibilityOptions) -> DrawOnSymbolEffect? {
        options.reduceMotion ? nil : .drawOn
    }
}

// MARK: - 便捷修饰器

/// 符号语义动效的降级挂载。
///
/// `symbolEffect(_:value:)` 要求非可选 effect，无法用 `nil` 表达「不挂载」。
/// 这里在 reduceMotion 时**完全不挂载**该修饰器 —— Apple 官方行为是关闭动效，
/// 而不是挂一个空动效。
extension View {
    /// 离散状态达成动效（如星标变为已标记）。
    func workspaceSymbolEffect<V: Equatable>(_ effect: BounceSymbolEffect?, value: V) -> some View {
        Group {
            if let effect {
                self.symbolEffect(effect, value: value)
            } else {
                self
            }
        }
    }

    /// 持续进行中动效（如同步、导出、AI 推理）。
    func workspaceSymbolEffect(_ effect: PulseSymbolEffect?, isActive: Bool) -> some View {
        Group {
            if let effect {
                self.symbolEffect(effect, isActive: isActive)
            } else {
                self
            }
        }
    }

    /// 符号首次绘制动效（需要 macOS 26）。
    @available(macOS 26.0, *)
    func workspaceSymbolEffect(_ effect: DrawOnSymbolEffect?) -> some View {
        Group {
            if let effect {
                self.symbolEffect(effect)
            } else {
                self
            }
        }
    }
}

private struct WorkspaceMotionModifier<V: Equatable>: ViewModifier {
    let animation: Animation?
    let value: V
    func body(content: Content) -> some View {
        content.animation(animation, value: value)
    }
}

extension View {
    /// 统一动效挂载点。animation 为 nil 时退化为瞬时变化（reduceMotion）。
    func workspaceMotion<V: Equatable>(_ animation: Animation?, value: V) -> some View {
        modifier(WorkspaceMotionModifier(animation: animation, value: value))
    }

    /// 缩放型动效的标准挂载：自动处理 reduceMotion 降级。
    func workspaceScale(_ scale: CGFloat, active: Bool, options: WorkspaceAccessibilityOptions) -> some View {
        scaleEffect(active ? scale : 1)
            .workspaceMotion(WorkspaceMotion.scale(options: options), value: active)
    }
}
