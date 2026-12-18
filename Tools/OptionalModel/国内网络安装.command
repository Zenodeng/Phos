#!/bin/zsh
# 国内网络一键安装：自动检查/安装 Python 3.11 + 国内镜像部署 MLX 环境、3.1 GB 底模与 Stage-4d DPO-v4d 适配器。
set -eu
TASK_DIR="${0:A:h}"

find_py311() {
  for cand in \
    "$(command -v python3.11 2>/dev/null || true)" \
    "/Library/Frameworks/Python.framework/Versions/3.11/bin/python3.11" \
    "/opt/homebrew/bin/python3.11" \
    "/usr/local/bin/python3.11"; do
    if [[ -n "$cand" && -x "$cand" ]]; then
      echo "$cand"
      return 0
    fi
  done
  return 1
}

PY311="$(find_py311 || true)"
if [[ -z "$PY311" ]]; then
  print '未检测到 Python 3.11，正在自动从国内镜像下载官方 Python 3.11.9 安装包…'
  PKG_TMP="$(mktemp -t phos-py311).pkg"
  trap 'rm -f "$PKG_TMP"' EXIT
  if ! curl -fL --connect-timeout 10 --retry 2 --progress-bar \
      "https://mirrors.huaweicloud.com/python/3.11.9/python-3.11.9-macos11.pkg" -o "$PKG_TMP"; then
    print '华为云镜像失败，改用 python.org 官方源…'
    curl -fL --connect-timeout 10 --retry 2 --progress-bar \
      "https://www.python.org/ftp/python/3.11.9/python-3.11.9-macos11.pkg" -o "$PKG_TMP"
  fi
  print '需要输入您的 Mac 登录密码以安装 Python 3.11.9：'
  sudo /usr/sbin/installer -pkg "$PKG_TMP" -target /
  PY311="$(find_py311 || true)"
  if [[ -z "$PY311" ]]; then
    print 'Python 3.11 安装后仍未找到，请手动安装后重试。'
    read '?按回车关闭…'
    exit 1
  fi
fi

export HF_ENDPOINT=https://hf-mirror.com
export PIP_INDEX_URL=https://pypi.tuna.tsinghua.edu.cn/simple
export PIP_TRUSTED_HOST=pypi.tuna.tsinghua.edu.cn
export PYTHONUNBUFFERED=1

print '使用国内镜像一键配置全套环境（底模 + MLX + DPO-v4d 适配器）：'
print "  Python $PY311"
print "  底模   $HF_ENDPOINT"
print "  依赖   $PIP_INDEX_URL"
print ''

"$PY311" "$TASK_DIR/install_model.py" --with-adapter --resume "$@"
read '?按回车关闭…'
