#!/usr/bin/env python3
"""Feed a paired N10 pen to the independent macOS user interface."""
import fcntl
import os
from pathlib import Path
import secrets
import signal
import socket
import subprocess as sp
import sys
import tempfile
import threading
import time

from bridge import find_n10, read_pen

APP=Path(__file__).parent/"Mac原生组件"/"汉王 Mac 手写.app"


def launch():
    if not APP.is_dir():
        raise RuntimeError("缺少「汉王 Mac 手写」应用。请先在项目目录运行 ./build-mac.sh。")
    usb="--usb" in sys.argv
    path=find_n10(not usb)
    secret=secrets.token_hex(16)
    with socket.socket() as listener:
        listener.bind(("127.0.0.1",0))
        listener.listen(3)
        listener.settimeout(1)
        args=["open","-n",str(APP),"--args",str(listener.getsockname()[1]),secret]
        if "--permissions" in sys.argv:
            args.append("--permissions")
        sp.run(args,check=True)
        end=time.monotonic()+25
        while time.monotonic()<end:
            try: client,_=listener.accept()
            except socket.timeout: continue
            client.settimeout(2)
            try:
                with client.makefile("rb") as stream:
                    accepted=stream.readline(64).strip()==secret.encode()
            except OSError:
                accepted=False
            if accepted: break
            client.close()
        else:
            raise RuntimeError("Mac 手写面板未连上。请关闭面板后再启动。")
        listener.close()
        with client:
            client.settimeout(None)
            client.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1)
            proc=sp.Popen(path,stdout=sp.PIPE,text=True,bufsize=1)
            def end_on_close():
                try: client.recv(1)
                except OSError: pass
                if proc.poll() is None: proc.terminate()
            threading.Thread(target=end_on_close,daemon=True).start()
            print("汉王已连上 Mac 手写面板。首次使用，请允许「辅助功能」。",flush=True)
            try:
                read_pen(proc,client,"--verify" in sys.argv,wireless=not usb)
            except (BrokenPipeError,ConnectionResetError,RuntimeError) as err:
                if proc.poll() is None or proc.returncode!=-signal.SIGTERM:
                    raise err
            finally:
                if proc.poll() is None: proc.terminate()
                try: proc.wait(timeout=2)
                except sp.TimeoutExpired: proc.kill()


if __name__=="__main__":
    try:
        lock=Path(tempfile.gettempdir())/f"hanvon-ppt-{os.getuid()}.lock"
        with lock.open("a") as f:
            try: fcntl.flock(f,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except BlockingIOError:
                raise RuntimeError("已有汉王手写在运行。切换平台前，请先退出当前手写面板。") from None
            launch()
    except KeyboardInterrupt:
        pass
    except (OSError,sp.SubprocessError,RuntimeError) as error:
        print(f"连接结束：{error}",file=sys.stderr)
        sys.exit(1)
