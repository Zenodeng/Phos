#!/usr/bin/env python3
"""Separate runtime/model & LoRA adapter installation; never includes personal photos."""
from __future__ import annotations

import argparse
from datetime import datetime
import hashlib
from http.client import HTTPException, IncompleteRead
import json
import os
from pathlib import Path
import platform
import shutil
import ssl
import subprocess
import sys
import tempfile
import time
import urllib.error
import urllib.parse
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


class _Redirect308Handler(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        if code == 308:
            code = 307
        return super().redirect_request(req, fp, code, msg, headers, newurl)

    http_error_308 = urllib.request.HTTPRedirectHandler.http_error_302


def build_ssl_context() -> ssl.SSLContext:
    cert_file = os.environ.get("SSL_CERT_FILE", "").strip()
    if cert_file:
        return ssl.create_default_context(cafile=cert_file)
    ctx = ssl.create_default_context()
    if ctx.cert_store_stats().get("x509_ca", 0) == 0:
        if os.path.isfile("/etc/ssl/cert.pem"):
            ctx.load_verify_locations(cafile="/etc/ssl/cert.pem")
        if ctx.cert_store_stats().get("x509_ca", 0) == 0:
            try:
                import certifi  # type: ignore

                ca_bundle = certifi.where()
                if ca_bundle and os.path.isfile(ca_bundle):
                    ctx.load_verify_locations(cafile=ca_bundle)
            except Exception:
                pass
    return ctx


def resolve_hf_endpoints() -> list[str]:
    raw = os.environ.get("HF_ENDPOINT", "").strip().rstrip("/")
    if not raw:
        if os.environ.get("PHOS_PREFER_CHINA_MIRROR") == "1":
            return ["https://hf-mirror.com", "https://huggingface.co"]
        return ["https://huggingface.co", "https://hf-mirror.com"]
    if raw == "https://hf-mirror.com":
        return ["https://hf-mirror.com", "https://huggingface.co"]
    if raw == "https://huggingface.co":
        return ["https://huggingface.co", "https://hf-mirror.com"]
    return [raw, "https://huggingface.co"]


def download_file_resumable(
    urls: list[str],
    dest_path: Path,
    part_path: Path,
    expected_sha: str,
    label: str,
    timeout: int = 60,
    attempts_per_url: int = 3,
    retry_delay: float = 1.0,
) -> str:
    if dest_path.is_file():
        if digest(dest_path) == expected_sha:
            part_path.unlink(missing_ok=True)
            return ""
        print(f"! 本地 {label} 校验不匹配，准备重新下载…", flush=True)
        dest_path.unlink(missing_ok=True)

    part_path.parent.mkdir(parents=True, exist_ok=True)
    opener = urllib.request.build_opener(
        _Redirect308Handler(),
        urllib.request.HTTPSHandler(context=build_ssl_context()),
    )

    errors: list[str] = []
    for url_idx, url in enumerate(urls):
        parsed = urllib.parse.urlsplit(url)
        host = parsed.netloc or url
        if url_idx > 0:
            print(f"▶ 切换备用下载源：{host}（{label}）…", flush=True)

        no_progress_attempts = 0
        total_attempts = 0
        max_total_attempts = max(attempts_per_url, 64)
        used_416_reset = False
        while no_progress_attempts < attempts_per_url and total_attempts < max_total_attempts:
            no_progress_attempts += 1
            total_attempts += 1
            existing = part_path.stat().st_size if part_path.is_file() else 0
            if existing > 0 and expected_sha and digest(part_path) == expected_sha:
                print(f"✓ 已下载的 {label} 分片校验通过，跳过重下", flush=True)
                dest_path.parent.mkdir(parents=True, exist_ok=True)
                part_path.replace(dest_path)
                return url
            headers = {
                "User-Agent": "Phos-Model-Installer/5.0.5",
                "ngrok-skip-browser-warning": "1",
            }
            if existing > 0:
                headers["Range"] = f"bytes={existing}-"
                print(
                    f"▶ 断点续传 {label}（{host}，已下载 {existing / 1e6:.1f} MB）…",
                    flush=True,
                )
            else:
                print(f"▶ 从 {host} 下载 {label}…", flush=True)

            req = urllib.request.Request(url, headers=headers)
            try:
                with opener.open(req, timeout=timeout) as resp:
                    status = resp.getcode() or 200
                    resumed = existing > 0 and status == 206
                    if resumed:
                        content_range = resp.headers.get("Content-Range", "").strip()
                        if not content_range.lower().startswith(f"bytes {existing}-"):
                            part_path.unlink(missing_ok=True)
                            raise ValueError(
                                f"服务器断点范围不匹配（期望 bytes {existing}-，实际 {content_range or '空'}）"
                            )
                        total = 0
                        if "/" in content_range:
                            tail = content_range.rsplit("/", 1)[1].strip()
                            if tail.isdigit():
                                total = int(tail)
                        if total == 0:
                            len_hdr = resp.headers.get("Content-Length", "").strip()
                            if len_hdr.isdigit():
                                total = existing + int(len_hdr)
                        mode = "ab"
                        received = existing
                    else:
                        if existing > 0:
                            if expected_sha and digest(part_path) == expected_sha:
                                print(f"✓ 已下载的 {label} 分片校验通过，跳过重下", flush=True)
                                dest_path.parent.mkdir(parents=True, exist_ok=True)
                                part_path.replace(dest_path)
                                return url
                            print(f"  {host} 不支持断点续传，从头下载 {label}…", flush=True)
                        mode = "wb"
                        received = 0
                        len_hdr = resp.headers.get("Content-Length", "").strip()
                        total = int(len_hdr) if len_hdr.isdigit() else 0

                    start_t = time.monotonic()
                    last_print_t = start_t
                    last_speed_t = start_t
                    last_speed_bytes = received
                    last_pct = int(received * 100 / total) if total > 0 else -1

                    with part_path.open(mode) as out:
                        while True:
                            chunk = resp.read(512 * 1024)
                            if not chunk:
                                break
                            out.write(chunk)
                            received += len(chunk)
                            now = time.monotonic()
                            pct = min(100, int(received * 100 / total)) if total > 0 else -1
                            time_due = (now - last_print_t) >= 0.6
                            pct_due = total >= 1_000_000 and pct > last_pct and (now - last_print_t) >= 0.25
                            done_now = total > 0 and received >= total
                            if time_due or pct_due or done_now:
                                dt = now - last_speed_t
                                if dt < 0.05:
                                    dt = max(now - start_t, 0.05)
                                    speed_mb = (received - (existing if resumed else 0)) / dt / 1e6
                                else:
                                    speed_mb = (received - last_speed_bytes) / dt / 1e6
                                speed_mb = max(0.0, speed_mb)
                                if total > 0:
                                    print(
                                        f"正在下载 {label}（{host}）：{received / 1e6:.1f} / {total / 1e6:.1f} MB（{pct}% · {speed_mb:.1f} MB/s）",
                                        flush=True,
                                    )
                                    last_pct = pct
                                else:
                                    print(
                                        f"正在下载 {label}（{host}）：{received / 1e6:.1f} MB（{speed_mb:.1f} MB/s）",
                                        flush=True,
                                    )
                                last_print_t = now
                                last_speed_t = now
                                last_speed_bytes = received

                if total > 0 and received < total:
                    raise IncompleteRead(b"", total - received)

                if received >= 20_000_000:
                    print(f"正在校验 {label} SHA-256…", flush=True)
                actual_sha = digest(part_path)
                if actual_sha != expected_sha:
                    part_path.unlink(missing_ok=True)
                    raise ValueError(
                        f"{label} SHA-256 校验失败：期望 {expected_sha[:16]}…，实际 {actual_sha[:16]}…"
                    )

                dest_path.parent.mkdir(parents=True, exist_ok=True)
                part_path.replace(dest_path)
                return url

            except urllib.error.HTTPError as exc:
                if exc.code == 416 and existing > 0 and part_path.is_file():
                    if digest(part_path) == expected_sha:
                        print(f"✓ 已缓存的 {label} 校验通过，完成续传", flush=True)
                        dest_path.parent.mkdir(parents=True, exist_ok=True)
                        part_path.replace(dest_path)
                        return url
                    print(f"! 已缓存分片校验失败，清除后重新下载 {label}…", flush=True)
                    part_path.unlink(missing_ok=True)
                    if not used_416_reset:
                        used_416_reset = True
                        no_progress_attempts -= 1
                        continue
                errors.append(f"{host}: HTTP {exc.code} {exc.reason}")
                if exc.code in (404, 410, 451):
                    print(f"! {host} 返回 HTTP {exc.code}（{label}），准备切换源…", flush=True)
                    break
                cur_size = part_path.stat().st_size if part_path.is_file() else 0
                if cur_size > existing:
                    no_progress_attempts = 0
                print(
                    f"! 连接 {host} 失败（HTTP {exc.code}），保留已下载 {cur_size / 1e6:.1f} MB，重试（{no_progress_attempts}/{attempts_per_url}）…",
                    flush=True,
                )
            except (urllib.error.URLError, HTTPException, ssl.SSLError, TimeoutError, OSError, ValueError) as exc:
                errors.append(f"{host}: {exc}")
                cur_size = part_path.stat().st_size if part_path.is_file() else 0
                if cur_size > existing:
                    no_progress_attempts = 0
                print(
                    f"! 连接 {host} 中断（{exc}），保留已下载 {cur_size / 1e6:.1f} MB 并重试（{no_progress_attempts}/{attempts_per_url}）…",
                    flush=True,
                )

            if no_progress_attempts < attempts_per_url and total_attempts < max_total_attempts and retry_delay > 0:
                time.sleep(retry_delay)

    detail = "；".join(errors[-4:]) if errors else "未知网络错误"
    raise RuntimeError(
        f"下载失败（已保留未完成分片，重试可断点续传）：{label} — {detail}"
    )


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
    adapter_stage = dest / "adapter.download"
    if adapter_zip is not None:
        zip_path = adapter_zip.expanduser().resolve()
        if not zip_path.is_file():
            raise RuntimeError(f"找不到指定的适配器 ZIP 文件：{zip_path}")
        print(f"使用本地适配器归档：{zip_path}", flush=True)
    else:
        adapter_stage.mkdir(parents=True, exist_ok=True)
        zip_path = adapter_stage / adapter_manifest["archiveName"]
        part_path = adapter_stage / f"{adapter_manifest['archiveName']}.part"
        try:
            download_file_resumable(
                [url],
                dest_path=zip_path,
                part_path=part_path,
                expected_sha=expected_sha,
                label="DPO-v4d 微调权重",
                timeout=60,
                attempts_per_url=3,
            )
        except RuntimeError:
            print(
                f"如网络受限，可用浏览器手动下载 {url} 后执行：python3 {HERE / 'install_model.py'} --install-adapter --adapter-zip /路径/{adapter_manifest['archiveName']}",
                flush=True,
            )
            raise

    got_zip_sha = digest(zip_path)
    if got_zip_sha != expected_sha:
        raise RuntimeError(
            f"适配器归档 SHA-256 校验失败：期望 {expected_sha}，实际 {got_zip_sha}"
        )
    print(f"✓ 归档 SHA-256 校验通过（{got_zip_sha[:16]}...）", flush=True)

    with tempfile.TemporaryDirectory(prefix="phos-adapter-stage.") as tmp:
        tmp_dir = Path(tmp)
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
        print("✓ 归档内 3 个适配器文件 SHA-256 校验全部通过", flush=True)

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
        if adapter_zip is None and adapter_stage.exists():
            shutil.rmtree(adapter_stage, ignore_errors=True)
        print(f"✓ 已安装最新微调权重至：{target_adapter}", flush=True)
        if backup_dir is not None:
            print(f"  旧版本权重已备份为：{backup_dir}", flush=True)
        if not (dest / "model" / "config.json").is_file():
            print("  提示：尚未检测到 3.1 GB 基础模型；若需启用本地 AI 修图，请再运行「安装模型.command」。", flush=True)
        print("请完全退出并重新打开 Phos，新权重将在下次 AI 修图时自动生效。", flush=True)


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
        marker = dest / ".venv/.phos-ready"
        marker.unlink(missing_ok=True)
        if (dest / ".venv").exists():
            shutil.rmtree(dest / ".venv", ignore_errors=True)
        try:
            subprocess.run([sys.executable, "-m", "venv", str(dest / ".venv")], check=True)
            subprocess.run([str(python), "-m", "pip", "install", "-r", str(HERE / "requirements.lock.txt")], check=True)
            subprocess.run(
                [str(python), "-c", 'import mlx.core,mlx_vlm,transformers;print("ok")'],
                check=True,
            )
            marker.write_text("ok\n", encoding="utf-8")
        except Exception:
            marker.unlink(missing_ok=True)
            raise

    model_ready = False
    if (dest / "model").is_dir():
        try:
            verify(dest / "model", manifest)
            model_ready = True
            print("✓ 检测到已有完整 Qwen3-VL-4B-Instruct-4bit 底模，跳过下载", flush=True)
        except Exception:
            print("! 本地 model 目录不完整，将重新下载并替换…", flush=True)

    if not model_ready:
        print("▶ 正在下载并校验 Qwen3-VL-4B-Instruct-4bit 底模（约 3.1 GB，支持断点续传）…", flush=True)
        stage = dest / "model.download"
        stage.mkdir(parents=True, exist_ok=True)
        stage_real = os.path.realpath(str(stage))

        files_items = list(manifest["files"].items())
        files_items.sort(key=lambda kv: (kv[0] == "model.safetensors", kv[0]))

        base_endpoints = resolve_hf_endpoints()
        preferred_endpoint: str | None = None
        total_files = len(files_items)
        repo = manifest["repo"]
        revision = manifest["revision"]

        for idx, (rel_name, expected_sha) in enumerate(files_items, 1):
            rel_path = Path(rel_name)
            if not rel_name or rel_path.is_absolute() or "\\" in rel_name or ".." in rel_path.parts:
                raise RuntimeError(f"清单内含非法文件路径：{rel_name}")
            dest_file = stage / rel_path
            dest_real = os.path.realpath(str(dest_file))
            if not dest_real.startswith(stage_real + os.sep):
                raise RuntimeError(f"清单内文件路径越界：{rel_name}")
            dest_file.parent.mkdir(parents=True, exist_ok=True)

            ordered_bases = (
                [preferred_endpoint] + [e for e in base_endpoints if e != preferred_endpoint]
                if preferred_endpoint
                else base_endpoints
            )
            encoded_rel = urllib.parse.quote(rel_name, safe="/")
            candidate_urls = [
                f"{base}/{repo}/resolve/{revision}/{encoded_rel}"
                for base in ordered_bases
            ]
            part_file = stage / f"{rel_name}.part"
            winning_url = download_file_resumable(
                candidate_urls,
                dest_path=dest_file,
                part_path=part_file,
                expected_sha=expected_sha,
                label=f"{rel_name}（{idx}/{total_files}）",
                timeout=60,
                attempts_per_url=3,
            )
            if winning_url:
                parsed = urllib.parse.urlsplit(winning_url)
                preferred_endpoint = f"{parsed.scheme}://{parsed.netloc}"

        shutil.rmtree(stage / ".cache", ignore_errors=True)
        for stale_part in stage.rglob("*.part"):
            stale_part.unlink(missing_ok=True)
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
