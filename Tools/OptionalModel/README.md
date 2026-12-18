# Phos 可选本地 AI 模型与微调权重

主应用与模型分开提供。此小包只含安装/更新脚本、固定版本依赖清单和校验清单，不含 3.1GB 底模、扩展微调权重或任何用户照片。

- 底模：`mlx-community/Qwen3-VL-4B-Instruct-4bit`
- 固定版本：`2fd8dacbdb8f1e54b8c005f081ec5bf79c56376b`
- 权重及配置约 3.1GB，此外还需 Python 和 MLX 依赖；建议至少预留 8GB 磁盘空间。
- 运行平台：Apple Silicon Mac，Phos 最低支持 macOS 15；16GB 统一内存为本机已测试配置，8GB 未验证。
- 模型上游许可证：Apache-2.0。Phos「仅供学术研究」的定位不改变模型原始许可。
- 来源：https://huggingface.co/mlx-community/Qwen3-VL-4B-Instruct-4bit

## 新用户安装

1. 安装 arm64 Python 3.11（https://www.python.org/downloads/macos/）。
2. 解压本包，双击「安装模型.command」。首次需联网，脚本从 Python 软件源安装固定运行依赖，从 Hugging Face 拉取固定模型版本，校验 16 个文件 SHA256。
   国内网络连不上 Hugging Face 时，改双击「国内网络安装.command」：它把下载源换成 `hf-mirror.com` 与清华 PyPI 镜像，流程与校验完全一致。
3. 默认安装到 `~/Library/Application Support/Phos/MLX`。Phos 会使用默认位置；自定义目录在「AI 修图 → 选择模型环境」选择包含 `.venv` 和 `model` 的外层文件夹。
4. 安装完毕后推理使用本机服务，无需把照片发送到云端。

脚本不会覆盖已有环境；安装中断后保留现场。需要重新安装时，可通过 `python3.11 install_model.py --environment /绝对路径/新的Phos-MLX` 安装到另一个空目录，然后在应用内选择。不要移动已建好的 venv；它包含绝对解释器路径。

## 已有模型

无需重复下载。运行 `python3 install_model.py --verify-only` 校验默认位置的文件、MLX 导入及已安装的用户扩展适配器；也可加 `--environment` 指定位置。直接下载 Hugging Face 文件只有权重，不会自动获得 MLX Python 运行环境。

## Stage-4d DPO-v4d 升级：全 36 层防偏紫审美微调权重更新（推荐）

从 Phos 4.9.1 起，应用按 `PHOS_PHOTO_AI_ADAPTER` → 用户目录 `~/Library/Application Support/Phos/MLX/adapter/` → 应用内置默认适配器 的顺序加载微调权重：

- 独立发布的 Stage-4d 36 层防偏紫审美微调包（`Phos-AI-Adapter-DPO-v4d.zip`，`244.47 MB` / 约 `233.14 MiB`）现托管于台湾直连节点（`files.zenodeng.com:8443`），不强行塞入主安装包或 Git 仓库。它在无护栏原生权重下实现 **32-case 生产验收 `32/32` 首次直出零违规**，24 例未见盲测 `Legacy-12` OKLab ΔE 降至 `9.11`（`PPR10K` 人像 ΔE 降至 `5.59`、`Stage-3-12` 专项降至 `9.95`），且过曝压亮与白墙场景实现 **0 偏紫**、`0/24` `tint <= -4`。
- **一键安装 / 升级**：解压本包后右键打开 **「更新AI微调权重.command」**（使用系统自带 `python3`，无需另装依赖），会自动从国内直连节点下载、核对归档及内部 3 个文件的 SHA-256、自动备份旧版 `adapter/` 为 `adapter-backup-*`，再热更新至 `~/Library/Application Support/Phos/MLX/adapter/`；重启 Phos 即刻生效。
- **离线 / 手动指定本地压缩包**：
  ```sh
  python3 install_model.py --install-adapter --adapter-zip ~/Downloads/Phos-AI-Adapter-DPO-v4d.zip
  ```

## 发布者

推荐提供 `Phos.app` 主程序下载 + 本安装小包 + GitHub Release 独立微调权重包三个入口。主程序与 Git 仓库不要嵌入开发者 `.venv`、大模型、训练集、122 MB 以上适配器权重、缓存或个人照片。需要离线镜像时，仅另打包校验后的 `model` 目录及上游 `LICENSE`/`NOTICE`，模型原始授权与 Phos 自身用途声明分开保留。
