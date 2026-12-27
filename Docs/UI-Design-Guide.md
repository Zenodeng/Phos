# Phos 界面设计指南（UI Design Guide）

> 适用范围：Phos macOS 正式版全部窗口、侧栏、检视器、滑杆、弹窗、浮窗与扩展界面。
> 本指南与当前代码架构（macOS 26 Liquid Glass + 动态主题系统）完全对齐；后续所有界面设计与修改均须以此为准。

---

## 1. 设计定位与核心原则

1. **摄影暗房画布优先**
   - 照片色彩必须绝对客观；画布底色保持中性无偏色（`WorkspaceTokens.canvasNSColor`：浅色 `white: 0.89` / 深色 `white: 0.035`）。
   - 界面控件克制、通透、低视觉噪音，不抢夺照片主体注意力。

2. **Pixelmator 级原生 macOS 26 工艺感**
   - 保留 **A（沉浸编辑）** 与 **B（连续选片）** 双工作区定位；不得为了视觉精简而移除既有高级摄影或 AI 功能。
   - 所有界面遵循原生 macOS 26 空间层级与 Liquid Glass 质感，不拼接跨平台扁平风格。

3. **统一设计系统，零手搓孤岛样式**
   - 颜色、字号、间距、圆角、按钮、标签、分段器、芯片、滑杆、弹窗载体必须复用项目既有 Token 与修饰器，禁止在单个视图内私自手绘类似外观。

4. **数据安全与无障碍红线**
   - 所有界面与主题偏好（外观、语言、主题色、面板宽度、布局方式）仅保存于 `UserDefaults`，**绝不**写入照片 sidecar。
   - 所有透明材质与弹性动效必须严格遵守系统「减少透明度」「增强对比度」「减少动态效果」设置。

---

## 2. 液态玻璃（Liquid Glass）分层与材质规范

Phos 采用清晰的三层材质职责划分，既保证全界面原生通透感，又确保 AppKit 壳层不变量与输入命中精准可靠：

| 层级 | 适用对象 | 标准实现 / API | 约束与禁止事项 |
| --- | --- | --- | --- |
| **AppKit 壳层载体** | 顶栏浮条、左右/底部侧栏浮板、同窗画布 HUD | `WorkspaceSurfaceSlot` / `WorkspaceGlassSurface.make(...)`（`NSGlassEffectView`） | 每个槽位保持单层玻璃，禁止嵌套多层 `NSGlassEffectView`；测试强不变量：`browser`、`inspector`、`modeSlot` 的 `NSGlassEffectView` 计数恒为 `1` |
| **顶层容器载体** | 独立 `.sheet`、嵌套 `.sheet`、`.popover` | `.workspaceSheetSurface()`、`.workspaceNestedSheet()`、`.workspacePopoverSurface()` | 由 macOS 26 系统托管原生液态玻璃圆角、阴影与箭头；**严禁**手动设 `.presentationBackground(.clear)` 后强塞同窗 `NSGlassEffectView` |
| **SwiftUI 交互控件** | 按钮、选中分类标签、筛选按钮、芯片、下拉触发器、分段器滑块、关闭胶囊、滑杆胶囊手柄 | `WorkspaceButtonStyle`、`WorkspaceGlassDecoration`、`.workspaceGlassChip`、`.workspaceGlassMenuChrome`、`WorkspaceGlassSegmentedControl`、`.workspaceGlassCapsule`、`SliderRow.sliderThumb`（`.glassEffect(...)`） | 原生 SwiftUI `.glassEffect` 不会增加 AppKit `NSGlassEffectView` 子视图计数；不得再以 `!insideGlassSurface` 为由把侧栏/弹窗内按钮降级回扁平灰矩形 |

### 编译与无障碍降级守卫

所有自定义 SwiftUI `.glassEffect(...)` 调用必须同时满足以下守卫条件，并提供语义一致的回退外观：

```swift
#if PHOS_NATIVE_GLASS
if #available(macOS 26.0, *),
   !options.reduceTransparency && !reduceTransparency && !disabledGlass {
    // 使用 .glassEffect(.regular.tint(...).interactive(enabled && !reduceMotion && !options.reduceMotion), in: ...)
} else {
    // 回退填充 + 描边
}
#else
// 回退填充 + 描边
#endif
```

- **减少透明度（`reduceTransparency` / `disabledGlass`）**：回退至实色面板（`WorkspaceTokens.panel` / `WorkspaceTokens.readoutColor`）或低透明填充 + 清晰边框，移除所有玻璃与模糊效果。
- **增强对比度（`increaseContrast` / `contrast == .increased`）**：控件描边线宽提升至 `1.4–1.5pt`，选中态与非选中态边界清晰可辨。
- **减少动态效果（`reduceMotion`）**：关闭 `.interactive(...)`、悬停/按压缩放动画、弹簧位移以及停靠过渡动画。

---

## 3. 色彩与动态主题系统

### 3.1 单一数据源链路

```text
AppTheme.shared (Sources/Phos/ThemeCustomization.swift)
   └─▶ ThemeColorSnapshot (线程安全只读快照，NSLock 保护)
          └─▶ NSColor.rfGold / rfGoldFill / rfGlassTint (Sources/Phos/Theme.swift)
                 └─▶ WorkspaceTokens.gold / goldFill / glassTint / accent (Sources/Phos/WorkspaceTokens.swift)
                        └─▶ StudioStyle.accent (Sources/Phos/StudioUI.swift)
```

> 解耦约束：`WorkspaceTokens.swift` 仅通过 `Color(nsColor: .rfGold / .rfGoldFill / .rfGlassTint)` 间接访问主题，不得直接依赖 `AppTheme`，以保证独立编译测试（如 `Tools/WorkspaceMaterialPolicyTest.swift`）零额外耦合。

### 3.2 主题预设与自定义入口

- **默认主题**：`柔香槟金`（`H = 37°`, `S = 44%`, `B = 80%`, `glassTintStrength = 42%`）。
- **内置预设**（8 套 + 自定义）：`柔香槟金`、`经典鎏金`、`冰川蓝`、`松石青`、`暮山紫`、`绯霞红`、`极简钛银`、`跟随系统`（读取 `NSColor.controlAccentColor`），以及通过取色器/滑杆自动切入的 `自定义`。
- **用户入口**（均打开 `ThemeCustomizationSheet`，含可交互实时演示区）：
  - 快捷键：`⌘,`
  - 菜单栏：`Phos` → `主题颜色与外观…`
  - 主窗口右上角 `⋯` 菜单：`主题颜色与外观… (⌘,)`
- **持久化**：仅写入 `UserDefaults` 的 `phos.ui.theme.*` 键与外观键 `rf.appearance`（`system` / `light` / `dark`）。

### 3.3 感知亮度校准与着色强度规则

- **浅底前景强调色（`lightGold`）**：当相对亮度 `L > 0.20` 时按感知幂函数压暗（下限 `0.36`），保证浅色面板上的小字、数字与圆点清晰可读（≥ ~4.2:1）。
- **深底前景强调色（`darkGold`）**：当相对亮度 `L < 0.36`（如深蓝/深紫）时抬升亮度（上限 `0.95`）并柔和饱和度，避免深底发暗发糊。
- **液态玻璃着色（`glassTint`）**：
  - 突出态（如 `✨ 自动`、`prominent: true`）：透明度为 `glassTintStrength × 0.76`（浅色）/ `0.84`（深色）。
  - 选中态（如激活按钮、选中标签、选中芯片）：透明度为 `glassTintStrength × 0.56`（浅色）/ `0.66`（深色）。
  - 回退实底填充：最低保留 `0.10` 不透明度，即使玻璃着色强度拉至 `0%`，无障碍降级态仍保留可辨识选中态。

### 3.4 实时联动铁律

- **严禁硬编码品牌强调色**：禁止在视图中写死 `#C9A876`、`Color.yellow`、`Color.blue` 作为选中态或品牌按钮颜色。
- **SwiftUI 视图订阅**：凡读取 `WorkspaceTokens.accent / gold / goldFill / glassTint` 或渲染 `.glassEffect(.regular.tint(...))` 的视图，必须声明 `@ObservedObject private var appTheme = AppTheme.shared`，并优先传入 `appTheme.glassTintColor(dark:)` 精确 sRGB 值，保障拖动色相/着色滑杆时 60fps 实时重绘。
- **AppKit 视图订阅**：必须监听 `AppTheme.didChange` 通知并原地刷新（如原地更新 `NSGlassEffectView.tintColor`、`contentTintColor`、`layer.borderColor`），**不得**为了换主题销毁或重建宿主载体。

### 3.5 语义色规范表

| Token (`WorkspaceTokens`) | 用途 | 规范说明 |
| --- | --- | --- |
| `primaryText` | 主标签、正文、激活标题 | 浅 `white: 0.10` / 深 `white: 0.96` |
| `secondaryText` | 辅助说明、单位、非激活标签 | 浅 `white: 0.23` / 深 `white: 0.79` |
| `error` | 报错、非法输入、破坏性操作 | 深浅自适应高对比红 |
| `warning` | 警告、临时旁路对比提示 | 深浅自适应琥珀橙 |
| `success` | 成功完成状态 | 深浅自适应沉稳绿 |
| `rating` | 评分星标 | 暖琥珀金（**禁用**浅底低对比的系统亮黄） |
| `channelRed / Green / Blue` | 直方图与 RGB 曲线 | 全仓共享同一组深浅自适应通道色 |
| `readoutColor / Top / Bottom` | 参数数值框、输入框底色 | 随浅深模式自适应微凸质感 |
| `subtleFill` | 搜索框、轻量分组卡片底色 | `Color.primary.opacity(0.045)` |
| `hairline` | 发丝分割线、常规边框 | `Color.primary.opacity(0.10)` |

---

## 4. 排版、间距与同心圆角体系

### 4.1 字号阶梯（`WorkspaceTokens.TypeSize`）

| Token | 尺寸 | 用途 |
| --- | --- | --- |
| `micro` | `10.5pt` | 微标签、分组头辅助字、EXIF 摘要、错误提示 |
| `metadata` | `11pt` | 数值读数、辅助按钮、小芯片、工具提示 |
| `parameter` | `12pt` | 参数名、常规表单与按钮文字 |
| `group` | `13pt` | 检视器分组标题、侧栏标题 |
| `panel` | `15pt` | 浮层标题、次级面板标题 |
| `dialog` | `20pt` | 弹窗主标题 |

- **等宽数字铁律**：凡参数读数、百分比、像素尺寸、缩放倍率、EXIF、计数与进度时间，一律使用 `.workspaceNumericFont(...)` 或 `.monospacedDigit()`，防止实时拖动时横向抖动。

### 4.2 间距阶梯（`WorkspaceTokens.Space`）

| Token | 尺寸 | 常见场景 |
| --- | --- | --- |
| `xs` | `4pt` | 同组紧密按钮、图标与文字、滑杆行内元素 |
| `sm` | `8pt` | 区块内行距、常规按钮间距 |
| `md` | `12pt` | 面板内边距、卡片 padding、侧栏与画布间距 |
| `lg` | `16pt` | 弹窗分组间距 |
| `xl` | `24pt` | 大型弹窗/引导页留白 |

### 4.3 同心圆角体系

| 层级 | 圆角 | 对应定义 / 说明 |
| --- | --- | --- |
| 工作区浮板载体 | `13pt` | `DockTransitionMath.baseCornerRadius = 13`（测试强不变量，**不可擅改**） |
| 同窗浮层 / 面板 | `16pt` | `WorkspaceTokens.panelRadius` |
| 弹窗区块卡片 | `10pt` | `WorkspaceTokens.cardRadius`（`WorkspaceFormSection`） |
| 检视器分类标签 | `9pt` | `InspectorPane` 顶部标签页 |
| 按钮 / 交互控件 | `6 / 7 / 8 / 10pt` | 随 `controlSize` 自动映射：`mini: 6`、`small: 7`、`regular: 8`、`large: 10` |
| 数值读数框 | `5–6pt` | `SliderRow` 为 `5pt`、`WorkspaceTokens.controlRadius = 6` |

- **分割线**：统一使用 `WorkspaceHairlineDivider()`（`0.5pt` `WorkspaceTokens.hairline`），避免生硬的系统粗分割线。

---

## 5. 组件选型与禁用清单（Do / Don't）

| 组件类型 | 必须使用（Do） | 禁止写法（Don't） |
| --- | --- | --- |
| 普通 / 选中 / 主操作按钮 | `WorkspaceButtonStyle(selected:prominent:)`（内含 `WorkspaceGlassDecoration`） | 未定制的 `.borderedProminent`、手绘扁平灰底 `RoundedRectangle` |
| 工具栏图标按钮 | `WorkspaceIconButton` / `ToolButton` / AppKit `WorkspaceToolButton` | 缺少选中态、无悬停反馈或无 `help` / `accessibilityLabel` 的裸图标按钮 |
| 分段选择器 | `WorkspaceGlassSegmentedControl` | 系统 `.pickerStyle(.segmented)` |
| 芯片与菜单触发器 | `.workspaceGlassChip(...)` / `.workspaceGlassMenuChrome(...)` | 手写不跟随主题的胶囊背景或边框 |
| 独立关闭 / 圆形浮标 | `.workspaceGlassCapsule(interactive: true)` | 扁平灰色 `Circle()` 背景 |
| 照片参数滑杆 | `SliderRow`（语义渐变轨道 + 双极中心填充 + 零点刻度 + 液态玻璃胶囊手柄 `18×11pt` / 拖动 `22×13.5pt`，端点 `pad: 11`、轨道高 `20pt` + 双击复位 + Option `0.2×` 慢速微调 + `SliderRoundTripPolicy.isEdit` + `ParameterEditCoordinator`） | 扁平白色圆点手柄、丢失高精度参数或绕过编辑事务的裸 `Slider` |
| 文本输入框 | `WorkspaceTextFieldStyle` / 读数框（Enter 确认、Esc 取消、非法输入保留原值并明示报错） | 静默吞掉非法输入或无焦点强调边框的裸输入框 |
| 顶层业务弹窗 | 注册至 `WorkspacePresentation` 并经 `WorkspaceSheetRouter` 串行呈现 | 在各视图分散挂载、可能互撞或重复弹出的裸 `.sheet` |
| 嵌套弹窗 | `.workspaceNestedSheet()`（转发语言、无障碍、降级开关与主题色） | 未转发环境属性的裸 `.sheet` |
| 浮窗气泡 | `.workspacePopoverSurface()` | 强塞第二层玻璃背景破坏原生箭头衔接 |

---

## 6. 工作区几何、防重叠与输入交互红线

1. **唯一布局数据源**：所有主窗口几何尺寸必须由 `WorkspaceLayout.resolve(...)`（`Sources/Phos/WorkspaceSessionState.swift`）计算：
   - 最小窗口尺寸：`1200 × 780pt`。
   - 安全画布区域：最小 `560 × 420pt`（72 种布局组合全过）。
   - 顶部工具容器高度：`36pt`；标准按钮命中框：`28 × 28pt`；系统交通灯与工具条共享 `y = topInset + 30pt` 垂直中线。
   - 右侧纵向工具栏固定 `6` 个核心画布工具，`railMaxY ≤ 196pt`。
   - 顶栏 `⋯` 菜单保持精简，`8 < moreMenuItemCount < 32`（当前 `25` 项）。
2. **防重叠与防裁切**：
   - 按钮、标签与分段项必须设置 `.lineLimit(1)` 及合理 `.minimumScaleFactor(...)`（通常 `0.8–0.85`）。
   - 文件名与路径使用 `.truncationMode(.middle)` 或 `.tail`。
   - 滑杆轨道必须留足与手柄放大态等宽的半幅 `pad`（`SliderRow` 为 `pad: 11`），保证 `0%` 与 `100%` 端点绝不裁切。
3. **焦点、草稿与窗口拖动**：
   - 显隐面板仅调整 `alpha` 与 `hitTest`，不得卸载视图树，确保 `firstResponder` 与未提交草稿不丢失。
   - 窗口背景禁止设置 `isMovableByWindowBackground = true`；仅显式标题空白区与玻璃工具条空白 padding 穿透至 `WorkspaceTitlebarDragView` 拖动窗口。
   - 不得借 `onDisappear` 静默提交旧参数草稿。

---

## 7. 动效、反馈与可访问性规范

- **统一弹簧曲线**：
  - 按钮按压 / 悬停：`.spring(response: 0.24–0.26, dampingFraction: 0.80)`；按压缩放 `0.97`、悬停 `1.018`。
  - 分段器与分类标签切换：`.spring(response: 0.30–0.36, dampingFraction: 0.82)`。
  - 滑杆手柄激活放大：`.spring(response: 0.18, dampingFraction: 0.80)`。
- **状态透明度**：禁用态按钮 `opacity = 0.38`（图标按钮 `0.35`），非激活窗口 `opacity = 0.80`；禁用按钮绝不触发悬停、按压或 `.interactive()` 动画。
- **减少动态效果一票否决**：所有动画与 `.interactive(...)` 必须判断 `reduceMotion || accessOptions.reduceMotion`。
- **可访问性与提示完整度**：
  - 所有图标按钮与工具按钮必须提供 `.help(L10n.tr(...))` 与 `.accessibilityLabel(L10n.tr(...))`。
  - 选中态控件必须附加 `.accessibilityAddTraits(.isSelected)`。
  - 破坏性按钮必须标明 `role: .destructive`（自动呈现 `WorkspaceTokens.error`）。
  - 滑杆需提供可读值与调节操作（`.accessibilityAdjustableAction`）及操作提示（如双击复位 / Option 微调）。

---

## 8. 本地化与 UI 变更验收流程

### 8.1 双语本地化

- 所有新增或修改的中文 UI 文案必须通过 `L10n.tr(...)` 包裹（保留文件名、用户输入、枚举 rawValue、参数/分组 ID 不变）。
- 同步在 `Resources/Localization/en.json` 添加对应英文词条，并执行：
  ```bash
  python3 Scripts/generate_localization.py && python3 Scripts/generate_localization.py --check
  ```

### 8.2 标准顺序验证清单（禁止并发 `swiftc -O`）

1. **本地化校验**：`python3 Scripts/generate_localization.py --check`
2. **壳层、布局与 R2/R3/R4 回归**（**必须使用全新临时目录**，避免旧 sidecar 污染断言）：
   ```bash
   rm -rf /tmp/phos-verify && bash Scripts/test_workspace_r4.sh /tmp/phos-verify/r4
   ```
   - 核验重点：`36 checks, 24 layouts`、`glassViews == 1`、`moreMenuItemCount` 在合法区间、`R4 complete: 250 checks`。
3. **材质策略测试**：编译并运行 `Tools/WorkspaceMaterialPolicyTest.swift`（依赖 `WorkspaceMaterials.swift`、`WorkspaceEnvironment.swift`、`WorkspaceTokens.swift`），预期 `PASS material policy: 12 cases`。
4. **正式构建并安装 `/Applications/Phos.app`**：`./build.sh`（自动保留旧包回退副本）。
5. **外观切换冒烟测试**：
   ```bash
   sh Scripts/test_appearance.sh /Applications/Phos.app /tmp/phos-verify/appearance
   ```
   - 核验重点：窗口与运行中 Dock 图标均正确完成 `light -> dark -> light` 切换。
6. **清理与边界**：删除 `/tmp/phos-verify`；绝不修改 `windows/`，绝不削弱任何测试断言，不回滚仓库内原有的未提交文件。
