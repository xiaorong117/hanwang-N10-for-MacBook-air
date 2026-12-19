#!/usr/bin/env python3
"""Feed one N10 input stream to the destination selected on the Mac panel."""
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

from bridge import find_n10, read_pen, windows_session

APP=Path(__file__).parent/"Mac原生组件"/"汉王 Mac 手写.app"


class PenRoute:
    # Panel commands: (M or W, request ID). Status frames use bit 7, which pen reports never set.
    def __init__(self, mac, report):
        self.mac = mac
        self.report = report
        self.lock = threading.Lock()
        self.cancel = None
        self.guest = None
        self.touching = False
        self.skip_contact = False

    def close(self):
        with self.lock:
            self.stop_windows()

    def stop_windows(self):
        if self.cancel is not None:
            self.cancel.set()
        if self.guest is not None:
            try: self.guest.shutdown(socket.SHUT_RDWR)
            except OSError: pass
        self.cancel = self.guest = None

    def select(self, destination, request):
        with self.lock:
            self.stop_windows()
            self.skip_contact = self.touching
            if destination == b"W":
                self.cancel = threading.Event()
                threading.Thread(target=self.run_windows, args=(self.cancel, request), daemon=True).start()

    def status(self, request, code):
        try: self.mac.sendall(bytes((request, 0, 0, 0, 0, 0, 0x80 | code)))
        except OSError: pass

    def run_windows(self, cancel, request):
        ready = False
        try:
            with windows_session(self.report, automatic=True, cancel=cancel) as guest:
                guest.settimeout(.35)
                with self.lock:
                    if cancel.is_set(): return
                    self.guest = guest
                    self.skip_contact = self.touching
                    ready = True
                    self.status(request, 1)
                print("Parallels Windows 手写已启用", flush=True)
                while not cancel.is_set():
                    try:
                        if not guest.recv(1): break
                    except socket.timeout: continue
        except (OSError, sp.SubprocessError, RuntimeError) as error:
            if not cancel.is_set(): print(f"Windows 手写：{error}", file=sys.stderr, flush=True)
        finally:
            with self.lock:
                if self.cancel is cancel:
                    self.guest = None
                    self.status(request, 3 if ready else 2)

    def monitor(self, proc):
        data = bytearray()
        try:
            while True:
                try: packet = self.mac.recv(1024)
                except socket.timeout: continue
                if not packet: break
                data.extend(packet)
                end = len(data) // 2 * 2
                for i in range(0, end, 2):
                    command = bytes(data[i:i+1])
                    if command in (b"M", b"W"):
                        self.select(command, data[i+1])
                del data[:end]
        except OSError: pass
        finally:
            self.close()
            if proc.poll() is None: proc.terminate()

    def sendall(self, frame):
        with self.lock:
            self.touching = bool(frame[6] & 2)
            if self.skip_contact and self.touching:
                return
            self.skip_contact = False
            if self.cancel is None:
                self.mac.sendall(frame)
            elif self.guest is not None:
                try: self.guest.sendall(frame)
                except OSError:
                    try: self.guest.shutdown(socket.SHUT_RDWR)
                    except OSError: pass
                    self.guest = None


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
                with client.makefile("rb", buffering=0) as stream:
                    accepted=stream.readline(64).strip()==secret.encode()
            except OSError:
                accepted=False
            if accepted: break
            client.close()
        else:
            raise RuntimeError("Mac 手写面板未连上。请关闭面板后再启动。")
        listener.close()
        with client:
            client.settimeout(.5)
            client.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1)
            proc=sp.Popen(path,stdout=sp.PIPE,text=True,bufsize=1)
            route = PenRoute(client, "--verify" in sys.argv)
            threading.Thread(target=route.monitor,args=(proc,),daemon=True).start()
            print("汉王已连上手写面板。可在面板里选择 Mac 应用或 Parallels Windows。",flush=True)
            try:
                read_pen(proc,route,route.report,wireless=not usb)
            except (BrokenPipeError,ConnectionResetError,RuntimeError) as err:
                if proc.poll() is None or proc.returncode!=-signal.SIGTERM:
                    raise err
            finally:
                route.close()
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
