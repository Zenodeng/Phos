#!/usr/bin/env python3
"""Separate runtime/model & LoRA adapter installation; never includes personal photos."""
from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import urllib.error
import urllib.request
import zipfile

HERE = Path(__file__).resolve().parent


def digest(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(8 * 1024 * 1024), b""):
            h.update(chunk)
    return h.hexdigest()


def verify(root: Path, manifest: dict) -> None:
    errors = [n for n, v in manifest["files"].items() if not (root / n).is_file() or digest(root / n) != v]
    if errors:
        raise RuntimeError("缺失或校验失败：" + ", ".join(errors))


def safe_extract_zip(zip_path: Path, dest_dir: Path) -> None:
    dest_real = os.path.realpath(str(dest_dir))
    with zipfile.ZipFile(zip_path, "r") as zf:
        for info in zf.infolist():
            name = info.filename
            if not name or name.startswith("/") or "\\" in name:
                raise RuntimeError(f"压缩包内含非法路径：{name}")
            target_real = os.path.realpath(os.path.join(dest_real, name))
            if target_real != dest_real and not target_real.startswith(dest_real + os.sep):
                raise RuntimeError(f"压缩包内路径越界：{name}")
        zf.extractall(dest_dir)


def download_file_stream(url: str, dest_path: Path) -> None:
    req = urllib.request.Request(
        url,
        headers={
            "User-Agent": "Phos-Model-Installer/5.0.1",
            "ngrok-skip-browser-warning": "1",
        },
    )
    print(f"正在下载微调权重包：{url}")
    try:
        with urllib.request.urlopen(req, timeout=120) as resp:
            total_hdr = resp.headers.get("Content-Length")
            total = int(total_hdr) if total_hdr and total_hdr.isdigit() else 0
            received = 0
            last_pct = -1
            with dest_path.open("wb") as out:
                while True:
                    chunk = resp.read(512 * 1024)
                    if not chunk:
                        break
                    out.write(chunk)
                    received += len(chunk)
                    if total > 0:
                        pct = int(received * 100 / total)
                        if pct // 5 > last_pct // 5 or received == total:
                            last_pct = pct
                            print(f"  下载进度：{received / 1e6:.1f} / {total / 1e6:.1f} MB ({pct}%)", flush=True)
                    else:
                        print(f"  已接收：{received / 1e6:.1f} MB", flush=True)
    except (urllib.error.URLError, urllib.error.HTTPError, OSError) as exc:
        raise RuntimeError(
            f"下载失败：{exc}\n"
            f"请检查网络连接，或使用浏览器手动下载：{url}\n"
            f"下载后可执行：python3 {HERE / 'install_model.py'} --install-adapter --adapter-zip /路径/{dest_path.name}"
        ) from exc


def install_adapter(
    dest: Path,
    adapter_manifest: dict,
    adapter_zip: Path | None = None,
    adapter_url: str | None = None,
) -> None:
    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise RuntimeError("此安装包用于 Apple Silicon Mac")

    expected_sha = adapter_manifest["archiveSHA256"]
    expected_files = adapter_manifest["files"]
    url = adapter_url or adapter_manifest["downloadURL"]

    dest.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="phos-adapter-stage.") as tmp:
        tmp_dir = Path(tmp)
        if adapter_zip is not None:
            zip_path = adapter_zip.expanduser().resolve()
            if not zip_path.is_file():
                raise RuntimeError(f"找不到指定的适配器 ZIP 文件：{zip_path}")
            print(f"使用本地适配器归档：{zip_path}")
        else:
            zip_path = tmp_dir / adapter_manifest["archiveName"]
            download_file_stream(url, zip_path)

        got_zip_sha = digest(zip_path)
        if got_zip_sha != expected_sha:
            raise RuntimeError(
                f"适配器归档 SHA-256 校验失败：期望 {expected_sha}，实际 {got_zip_sha}"
            )
        print(f"✓ 归档 SHA-256 校验通过（{got_zip_sha[:16]}...）")

        extract_dir = tmp_dir / "extracted"
        extract_dir.mkdir(parents=True, exist_ok=True)
        safe_extract_zip(zip_path, extract_dir)

        candidate_dir = None
        for mf in extract_dir.rglob("manifest.json"):
            parent = mf.parent
            if all((parent / fn).is_file() for fn in expected_files):
                candidate_dir = parent
                break
        if candidate_dir is None:
            raise RuntimeError("解压后的归档中缺少完整的适配器文件（adapters.safetensors / adapter_config.json / manifest.json）")

        verify(candidate_dir, adapter_manifest)
        print("✓ 归档内 3 个适配器文件 SHA-256 校验全部通过")

        staging = dest / f"adapter.staging.{os.getpid()}"
        if staging.exists():
            shutil.rmtree(staging)
        shutil.copytree(candidate_dir, staging)

        target_adapter = dest / "adapter"
        backup_dir = None
        if target_adapter.exists():
            stamp = datetime.now().strftime("%Y%m%d-%H%M%S")
            backup_dir = dest / f"adapter-backup-{stamp}"
            suffix = 1
            while backup_dir.exists():
                backup_dir = dest / f"adapter-backup-{stamp}-{suffix}"
                suffix += 1
            target_adapter.rename(backup_dir)

        try:
            staging.rename(target_adapter)
        except Exception:
            if backup_dir is not None and backup_dir.exists() and not target_adapter.exists():
                backup_dir.rename(target_adapter)
            shutil.rmtree(staging, ignore_errors=True)
            raise

        verify(target_adapter, adapter_manifest)
        print(f"✓ 已安装最新微调权重至：{target_adapter}")
        if backup_dir is not None:
            print(f"  旧版本权重已备份为：{backup_dir}")
        if not (dest / "model" / "config.json").is_file():
            print("  提示：尚未检测到 3.1 GB 基础模型；若需启用本地 AI 修图，请再运行「安装模型.command」。")
        print("请完全退出并重新打开 Phos，新权重将在下次 AI 修图时自动生效。")


def main() -> None:
    p = argparse.ArgumentParser(description="Phos 可选本地 AI 模型与微调权重安装/校验工具")
    p.add_argument(
        "--environment",
        type=Path,
        default=Path.home() / "Library/Application Support/Phos/MLX",
        help="目标 MLX 模型环境目录（默认 ~/Library/Application Support/Phos/MLX）",
    )
    p.add_argument("--verify-only", action="store_true", help="仅校验本地模型环境（以及扩展适配器若存在）")
    p.add_argument("--install-adapter", action="store_true", help="下载或从本地 ZIP 安装/更新 36 层 DPO-v4d 防偏紫微调权重")
    p.add_argument("--with-adapter", action="store_true", help="完成底模与 MLX 环境配置后，继续下载并安装 DPO-v4d 微调权重")
    p.add_argument("--resume", action="store_true", help="目标目录已存在部分文件时校验并跳过已完成步骤，补全缺失组件")
    p.add_argument("--adapter-zip", type=Path, default=None, help="配合 --install-adapter / --with-adapter 使用的本地 ZIP 路径")
    p.add_argument("--adapter-url", type=str, default=None, help="覆盖 adapter-manifest.json 中的下载 URL")
    a = p.parse_args()

    dest = a.environment.expanduser().resolve()
    manifest = json.loads((HERE / "model-manifest.json").read_text(encoding="utf-8"))
    adapter_manifest_path = HERE / "adapter-manifest.json"
    adapter_manifest = (
        json.loads(adapter_manifest_path.read_text(encoding="utf-8"))
        if adapter_manifest_path.is_file()
        else None
    )

    if a.verify_only:
        verify(dest / "model", manifest)
        python = dest / ".venv/bin/python"
        if not python.is_file():
            raise RuntimeError("模型权重完整，但缺少 MLX 运行环境")
        subprocess.run(
            [str(python), "-c", 'import mlx.core,mlx_vlm,transformers;print("MLX runtime imports passed")'],
            check=True,
        )
        print("模型文件和运行环境检查通过：", dest)
        user_adapter = dest / "adapter"
        if (user_adapter / "manifest.json").is_file():
            ad_meta = json.loads((user_adapter / "manifest.json").read_text(encoding="utf-8"))
            ad_name = ad_meta.get("name", "未命名适配器")
            if adapter_manifest is not None:
                try:
                    verify(user_adapter, adapter_manifest)
                    print(f"扩展微调权重检查通过：{ad_name}（匹配 {adapter_manifest.get('version')}）")
                except RuntimeError as exc:
                    print(f"检测到用户目录适配器：{ad_name}（与当前清单 {adapter_manifest.get('version')} 不同或已定制：{exc}）")
            else:
                print(f"检测到用户目录适配器：{ad_name}")
        else:
            print("用户目录暂未安装扩展微调权重（Phos 将自动使用内置微调适配器）。")
        sys.exit(0)

    if a.install_adapter:
        if adapter_manifest is None:
            raise RuntimeError(f"缺少 {adapter_manifest_path}")
        install_adapter(dest, adapter_manifest, adapter_zip=a.adapter_zip, adapter_url=a.adapter_url)
        sys.exit(0)

    if platform.system() != "Darwin" or platform.machine() != "arm64":
        raise RuntimeError("此安装包用于 Apple Silicon Mac")
    if sys.version_info[:2] != (3, 11):
        raise RuntimeError("请使用 Python 3.11 运行安装脚本")
    # Existing environment is verified and kept; partial custom installs need manual repair unless --resume is specified.
    if not a.resume and ((dest / ".venv").exists() or (dest / "model").exists()):
        raise RuntimeError(
            "目标已有模型或运行环境。请先用 --verify-only 检查，或加 --resume 补全缺失组件；新装可用 --environment 另选空文件夹。"
        )
    dest.mkdir(parents=True, exist_ok=True)
    python = dest / ".venv/bin/python"
    venv_ready = False
    if python.is_file():
        chk = subprocess.run(
            [str(python), "-c", 'import mlx.core,mlx_vlm,transformers;print("ok")'],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
        )
        venv_ready = chk.returncode == 0
    if venv_ready:
        print("✓ 检测到已有完整的 MLX Python 运行环境，跳过环境安装", flush=True)
    else:
        print("▶ 正在创建 Python 3.11 虚拟环境并安装 MLX 依赖…", flush=True)
        if (dest / ".venv").exists():
            shutil.rmtree(dest / ".venv", ignore_errors=True)
        subprocess.run([sys.executable, "-m", "venv", str(dest / ".venv")], check=True)
        subprocess.run([str(python), "-m", "pip", "install", "-r", str(HERE / "requirements.lock.txt")], check=True)

    model_ready = False
    if (dest / "model").is_dir():
        try:
            verify(dest / "model", manifest)
            model_ready = True
            print("✓ 检测到已有完整 Qwen3-VL-4B-Instruct-4bit 底模，跳过下载", flush=True)
        except Exception:
            print("! 本地 model 目录不完整，将重新下载并替换…", flush=True)

    if not model_ready:
        print("▶ 正在下载并校验 Qwen3-VL-4B-Instruct-4bit 底模（约 3.1 GB）…", flush=True)
        stage = dest / "model.download"
        if stage.exists():
            shutil.rmtree(stage, ignore_errors=True)
        env = dict(os.environ, HF_HUB_DISABLE_XET="1")
        env.pop("HF_HUB_OFFLINE", None)
        env.pop("TRANSFORMERS_OFFLINE", None)
        subprocess.run(
            [
                str(python),
                "-c",
                "from huggingface_hub import snapshot_download; import sys; snapshot_download(sys.argv[1],revision=sys.argv[2],local_dir=sys.argv[3])",
                manifest["repo"],
                manifest["revision"],
                str(stage),
            ],
            env=env,
            check=True,
        )
        verify(stage, manifest)
        if (dest / "model").exists():
            shutil.rmtree(dest / "model", ignore_errors=True)
        stage.rename(dest / "model")

    (dest / "model-installation.json").write_text(
        json.dumps(
            {
                "repo": manifest["repo"],
                "revision": manifest["revision"],
                "verifiedFiles": len(manifest["files"]),
                "status": "passed",
            },
            indent=2,
        ),
        encoding="utf-8",
    )

    if a.with_adapter:
        if adapter_manifest is None:
            raise RuntimeError(f"缺少 {adapter_manifest_path}")
        adapter_ready = False
        user_adapter = dest / "adapter"
        if a.adapter_zip is None and a.adapter_url is None and user_adapter.is_dir():
            try:
                verify(user_adapter, adapter_manifest)
                adapter_ready = True
                print(f"✓ 检测到已有 {adapter_manifest.get('name', 'DPO-v4d')} 适配器，跳过下载", flush=True)
            except Exception:
                pass
        if not adapter_ready:
            print("▶ 正在下载并安装 Stage-4d DPO-v4d 微调权重…", flush=True)
            install_adapter(dest, adapter_manifest, adapter_zip=a.adapter_zip, adapter_url=a.adapter_url)

    print("✓ 一键配置与校验全部完成：", dest, flush=True)
    print("请在 Phos → AI 修图（或扩展与模型中心）直接使用。", flush=True)


if __name__ == "__main__":
    main()
