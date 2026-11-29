#!/bin/zsh
set -eu
TASK_DIR="${0:A:h}"
python3 "$TASK_DIR/install_model.py" --install-adapter "$@"
read '?按回车关闭…'
