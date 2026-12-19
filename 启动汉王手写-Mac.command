#!/bin/zsh
export PATH="/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:$PATH"
export PYTHONDONTWRITEBYTECODE=1
cd -- "${0:A:h}" || exit 1
if ! python3 mac_ink_bridge.py "$@"; then
  printf '\n按回车关闭。'
  read -r
fi
