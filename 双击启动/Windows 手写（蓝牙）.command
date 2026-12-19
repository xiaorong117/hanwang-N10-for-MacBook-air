#!/bin/zsh
"${0:A:h:h}/Mac终端脚本/n10" windows bluetooth "$@"
result=$?
if (( result )) && [[ -t 0 ]]; then
  printf '\n按回车关闭。'
  read -r
fi
exit $result
