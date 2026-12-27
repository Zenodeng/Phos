## Phos 5.1.0 · macOS

### 底层核心性能优化

| 测试项目 | 优化前 | 优化后 | 耗时降低 |
| --- | ---: | ---: | ---: |
| 5,000 条图库记录调色保存及列表更新 | 337.46 ms | 1.01 ms | 99.7% |
| 智能选片单条更新 | 29.50 ms | 0.92 ms | 96.9% |
| 3,000 个同名导出文件自动命名 | 441.84 ms | 35.92 ms | 91.9% |
| 串行 JPEG 导出，长边 2,200 像素 | 87.75 ms | 52.89 ms | 39.7% |
| 编辑工作区首次显示 | 758.14 ms | 567.01 ms | 25.2% |
| 10 张景深合成，固定已对齐帧 | 4,083.50 ms | 1,949.24 ms | 52.3% |

- **底层可靠性与内存优化**。虚拟副本缩略图、重命名与跨窗口编辑完全隔离；批量编辑与打星期间的手动调色改为基于快照并发安全合并，保留冲突快照且绝不覆盖损坏 JSON；复杂编辑记录移至后台合并准备并在退出/切换前完整落盘；目录扫描即时取消；智能选片索引升级为 SQLite 事务增量写入（保留旧 JSON 只读迁移）；LibRaw 完整解码去除大尺寸浮点中间拷贝，Sony α6700/α7 III、Nikon Z6、Canon EOS R6 样片峰值常驻内存降低 290–469 MiB；批量导出冻结选区与目标名并支持安全取消与续跑。
- **交互动效与动态主题**。新增统一动效基元 `WorkspaceMotion` 与 SF Symbol 语义动效（100% 遵循「减少动态效果」降级）；新增 8 套预设主题色（香槟金、琥珀金、冰川蓝、青黛、鸢尾紫、珊瑚玫瑰、钛灰、跟随系统）与自定义强调色实时切换。
- **我的 Agent 连接（Codex / WorkBuddy / MCP）**。支持在 Phos 内开启或接续 Codex 共享对话，或通过本机 MCP 连接 WorkBuddy 等客户端；显式分项授权选片、调色与安全导出，支持一键撤销批调与随时断开。
- **云端视觉 API 与 Qwen 管线升级**。新增可选云端视觉模型接入（内置阿里云百炼预设及自定义 OpenAI 兼容服务，免装本地 Python/MLX，密钥可选保存至钥匙串）；常用局部修图指令改为本机分流提速。
- **内置大师摄影参考库与联网灵感参考图**。内置经典摄影大师作品参考库，参考图对色面板新增联网开源灵感图检索。

适用于 Apple 芯片 Mac，macOS 15 或更高版本。推荐下载 DMG，ZIP 为备选。使用本地签名，未经 Apple 公证。[首次安装指南](https://zenodeng.com/help#install)

## English

| Benchmark | Before | After | Reduction |
| --- | ---: | ---: | ---: |
| Save grade & refresh 5,000-item library | 337.46 ms | 1.01 ms | 99.7% |
| Single Smart Culling index update | 29.50 ms | 0.92 ms | 96.9% |
| Auto-name 3,000 colliding exports | 441.84 ms | 35.92 ms | 91.9% |
| Serial JPEG export (2,200 px long edge) | 87.75 ms | 52.89 ms | 39.7% |
| Edit workspace initial display | 758.14 ms | 567.01 ms | 25.2% |
| 10-frame focus stack (pre-aligned frames) | 4,083.50 ms | 1,949.24 ms | 52.3% |

- **Core reliability & memory**: Isolated virtual copy previews and renames; snapshot-based merge for concurrent batch/rating and manual edits; background preparation and safe flush before quit for large edit records (never overwriting corrupt JSON); cancellable folder scanning; SQLite incremental Smart Culling index (read-only legacy JSON migration); LibRaw full-decode peak RSS reduced by 290–469 MiB across Sony α6700/α7 III, Nikon Z6 and Canon EOS R6 samples; safe frozen batch exports with collision protection and resume.
- **Motion & dynamic themes**: Added unified `WorkspaceMotion` primitives and semantic SF Symbol animations with 100% Reduce Motion compliance, plus 8 preset themes (Champagne, Amber Gold, Glacier Blue, Sage Teal, Iris Violet, Coral Rose, Titanium, System) and custom accent colors.
- **My Agent (Codex / WorkBuddy / MCP)**: Start or resume Codex shared threads inside Phos, or connect WorkBuddy and other local MCP clients with explicit per-capability permissions, batch undo and instant disconnect.
- **Cloud Vision API & Qwen routing**: Optional cloud vision endpoint support (built-in Alibaba Cloud Bailian preset or custom OpenAI-compatible HTTPS APIs with optional Keychain storage, no local Python/MLX required), plus local fast-path routing for common adjustments.
- **Master Library & Inspiration search**: Bundled classic photography masterworks reference library and online open-source inspiration lookup in Color Match.

Apple silicon, macOS 15 or later. Ad hoc signed and not notarized. [Installation guide](https://zenodeng.com/en/help#install)
