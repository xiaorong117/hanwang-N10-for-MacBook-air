#!/bin/zsh
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
export PYTHONDONTWRITEBYTECODE=1
cd -- "${0:A:h}" || exit 1
python3 bridge.py --bluetooth "$@"
if [[ $? -ne 0 ]]; then
  printf '\n按回车关闭。'
  read -r
fi
