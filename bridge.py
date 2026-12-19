#!/usr/bin/env python3
"""Read only the N10 pen input and forward its reports to the local Windows VM."""
import base64
from contextlib import contextmanager
import fcntl
import os
from pathlib import Path
import re
import secrets
import shutil
import signal
import socket
import struct
import subprocess as sp
import sys
import tempfile
import time

ROOT = Path(__file__).resolve().parent
VM = "Windows 11"
ADB = shutil.which("adb") or "/opt/homebrew/bin/adb"
PRL = shutil.which("prlctl") or "/usr/local/bin/prlctl"

def output(*args):
    return sp.check_output(args, text=True, timeout=8)

def find_n10(wireless=False):
    from hanvon_wifi import MODELS, choose, rows
    if wireless:
        targets = [choose(ADB, force_pair="--pair" in sys.argv)]
    else:
        targets = [transport for transport, usb in rows(ADB) if usb]
    for target in targets:
        cmd = [ADB, "-s", target, "shell"]
        if output(*cmd, "getprop", "ro.product.model").strip() not in MODELS:
            continue
        caps = output(*cmd, "getevent", "-lp")
        for dev in re.split(r"(?=add device \d+:)", caps):
            if '"pen_touch"' in dev and "ABS_PRESSURE" in dev:
                event = re.search(r"/dev/input/event\d+", dev)[0]
                # Get the current coordinates immediately before opening the same device stream.
                return cmd + [f"getevent -lp {event}; exec getevent -lt {event}"]
    if wireless:
        raise RuntimeError("无线汉王已连接，但未发现笔尖输入。请确认汉王已解锁。")
    raise RuntimeError("未找到已授权的 USB 汉王。请检查数据线、解锁汉王并确认 USB 调试授权。")

def windows_source():
    desktop = Path.home() / "Desktop"
    relative = ROOT.relative_to(desktop)
    path = r"\\Mac\Home\Desktop" + "\\" + "\\".join((*relative.parts, "Receiver.cs"))
    return "'" + path.replace("'", "''") + "'"

def windows(host, port, token, test=False, automatic=False):
    code = r"""
$ErrorActionPreference = 'Stop'
try {
    $ProgressPreference = 'SilentlyContinue'
    Add-Type -TypeDefinition (Get-Content -Raw -Encoding UTF8 __SOURCE__) -ReferencedAssemblies System.Windows.Forms,System.Drawing
    [HanvonInk.Receiver]::Run('__HOST__', __PORT__, '__TOKEN__', __TEST__, __AUTO__)
} catch {
    Write-Error $_
}
"""
    code = code.replace("__SOURCE__",windows_source()).replace("__HOST__",host).replace("__PORT__",str(port)).replace("__TOKEN__",token).replace("__TEST__", "$true" if test else "$false")
    code = code.replace("__AUTO__", "$true" if automatic else "$false")
    return sp.Popen([PRL,"exec",VM,"--current-user","powershell.exe","-NoProfile","-WindowStyle","Hidden","-EncodedCommand",base64.b64encode(code.encode("utf-16le")).decode()])

def network():
    info = output(PRL,"exec",VM,"powershell.exe","-NoProfile","-Command",
                  "(Get-NetIPConfiguration | Where-Object IPv4DefaultGateway | Select-Object -First 1).IPv4Address.IPAddress").strip()
    if not re.fullmatch(r"10\.211\.55\.\d+", info):
        raise RuntimeError("Windows 11 当前不在 Parallels 的共享网络上。")
    return "10.211.55.2", info

def read_pen(proc, client, report=False, wireless=False):
    x = y = p = 0
    ready = set()
    tip = pen = eraser = finger = False
    last = None
    count, min_pressure, max_pressure = 0, 1024, 0
    for line in proc.stdout:
        if ": value " in line:
            axis = re.search(r"\bABS_([XY])\s*: value (-?\d+)", line)
            if axis:
                if axis[1] == "X":
                    x = int(axis[2]); ready.add("x")
                else:
                    y = int(axis[2]); ready.add("y")
        parts = line.split()
        if len(parts) < 4:
            continue
        kind, key, val = parts[-3:]
        if kind == "EV_ABS":
            if key == "ABS_X":
                x = int(val,16); ready.add("x")
            elif key == "ABS_Y":
                y = int(val,16); ready.add("y")
            elif key == "ABS_PRESSURE":
                p = min(1024, int(val,16))
        elif kind == "EV_KEY":
            on = val == "DOWN"
            if key in ("BTN_DIGI", "BTN_TOOL_PEN"):
                pen = on
            elif key == "BTN_TOOL_RUBBER":
                eraser = on
            elif key == "BTN_TOOL_FINGER":
                finger = on
            elif key == "BTN_TOUCH":
                tip = on
        elif kind == "EV_SYN" and key == "SYN_REPORT" and len(ready) == 2:
            active = (pen or eraser) and not finger
            down = active and tip
            frame = (max(0,min(1872,x)), max(0,min(1404,y)), p if down else 0,
                     int(active) | (int(down)<<1) | (int(eraser)<<2 if active else 0))
            if frame != last and (active or last is not None and last[3]):
                client.sendall(struct.pack("<HHHB", *frame))
                if report and down:
                    count += 1
                    min_pressure, max_pressure = min(p,min_pressure), max(p,max_pressure)
                if report and last is not None and last[3]&2 and not down and count:
                    print(f"一笔：{count} 个有变化的笔尖报告，压感 {min_pressure}–{max_pressure}/1024",flush=True)
                    count, min_pressure, max_pressure = 0, 1024, 0
            last = frame
    raise RuntimeError("汉王 Wi-Fi 已断开。请确认无线调试仍开启。" if wireless else "汉王 USB 已断开。")


def read_bluetooth(proc,client,report=False):
    pending=bytearray()
    last=0
    count=0
    for_chunk=proc.stdout.read
    while True:
        chunk=for_chunk(4096)
        if not chunk:
            raise RuntimeError("汉王蓝牙已断开。请确认汉王的「蓝牙手写」仍开启。")
        client.sendall(chunk)
        if report:
            pending.extend(chunk)
            while len(pending)>=7:
                flags=pending[6]
                if flags&2:
                    count+=1
                elif last&2 and count:
                    print(f"蓝牙收笔：{count} 个笔尖报告。",flush=True)
                    count=0
                last=flags
                del pending[:7]

@contextmanager
def windows_session(report=False, automatic=False, cancel=None):
    def cancelled():
        return cancel is not None and cancel.is_set()

    host, guest = network()
    token = secrets.token_hex(16)
    if cancelled():
        raise RuntimeError("已取消 Windows 手写。")
    with socket.socket() as listener:
        listener.bind((host,0))
        listener.listen(3)
        listener.settimeout(.25)
        app = windows(host,listener.getsockname()[1],token,report,automatic)
        try:
            until = time.monotonic()+35
            while time.monotonic() < until and not cancelled():
                if app.poll() is not None:
                    raise RuntimeError("Windows 接收器已退出。")
                try:
                    client, addr = listener.accept()
                except socket.timeout:
                    continue
                client.settimeout(2)
                if addr[0] != guest:
                    client.close()
                    continue
                try:
                    with client.makefile("rb") as file:
                        authenticated = file.readline(64).strip() == token.encode()
                except OSError:
                    authenticated = False
                if authenticated:
                    break
                client.close()
            else:
                if cancelled():
                    raise RuntimeError("已取消 Windows 手写。")
                raise RuntimeError("Windows 接收器连接超时。")
            with client:
                listener.close()
                client.settimeout(None)
                client.setsockopt(socket.IPPROTO_TCP,socket.TCP_NODELAY,1)
                yield client
        finally:
            try:
                app.wait(timeout=.5 if cancelled() else 2)
            except sp.TimeoutExpired:
                app.terminate()

def main():
    report = "--verify" in sys.argv
    bluetooth = "--bluetooth" in sys.argv
    wireless = "--wifi" in sys.argv
    path = None if bluetooth else find_n10(wireless)
    print("正在打开 Windows 里的汉王手写面板…",flush=True)
    with windows_session(report) as client:
        if bluetooth:
            from hanvon_bluetooth import start
            print("正在连接汉王蓝牙手写…",flush=True)
            process = start(ADB,force_setup="--setup" in sys.argv)
        else:
            process = sp.Popen(path,stdout=sp.PIPE,text=True,bufsize=1)
        link = "蓝牙" if bluetooth else ("Wi-Fi" if wireless else "USB")
        print(f"汉王 {link} 已就绪。请在 Windows 控制面板启用后，到目标应用选择绘图工具。",flush=True)
        import threading
        def monitor():
            try: client.recv(1)
            except OSError: pass
            if process.poll() is None: process.terminate()
        threading.Thread(target=monitor,daemon=True).start()
        try:
            if bluetooth:
                read_bluetooth(process,client,report)
            else:
                read_pen(process,client,report,wireless)
        except (BrokenPipeError, ConnectionResetError, RuntimeError) as err:
            if process.poll() is None or process.returncode != -signal.SIGTERM:
                raise err
        finally:
            if process.poll() is None: process.terminate()

if __name__ == "__main__":
    try:
        # Keep a second launch from creating another virtual pen on this Mac.
        lock_path = Path(tempfile.gettempdir()) / ("hanvon-ppt-" + str(os.getuid()) + ".lock")
        with lock_path.open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                raise RuntimeError("手写已在运行，请切到 Windows 查看控制面板。")
            main()
    except KeyboardInterrupt:
        pass
    except Exception as error:
        print(f"连接结束：{error}",file=sys.stderr)
        sys.exit(1)
