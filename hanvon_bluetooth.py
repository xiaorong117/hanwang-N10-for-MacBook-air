"""Bluetooth Low Energy pen data; ADB is only used to bootstrap the tablet."""
import json
import os
from pathlib import Path
import re
import secrets
import select
import subprocess as sp
import tempfile
import time

from hanvon_wifi import identity, rows

COMPONENTS = Path(__file__).parent / "蓝牙组件"
HOST = COMPONENTS / "BluetoothHost"
DEX = COMPONENTS / "PenServer.dex"
APK = COMPONENTS / "汉王手写蓝牙.apk"
CONFIG = Path.home() / "Library" / "Application Support" / "HanvonPptInk" / "bluetooth.json"
ANDROID = "/data/local/tmp/hanvon-ppt-bt"
GREETING = b"HANVON-BT-1\n"

def config():
    try:
        data=json.loads(CONFIG.read_text())
        if isinstance(data,dict) and re.fullmatch(r"[a-f0-9]{48}",data.get("token","")):
            return data
    except (OSError,ValueError,TypeError):
        pass
    return {}

def save(data):
    CONFIG.parent.mkdir(parents=True,exist_ok=True)
    fd=os.open(str(CONFIG),os.O_WRONLY|os.O_CREAT|os.O_TRUNC,0o600)
    with os.fdopen(fd,"w") as out:
        os.fchmod(out.fileno(),0o600)
        json.dump(data,out)

def target(adb,cfg):
    for transport,_ in sorted(rows(adb),key=lambda row: not row[1]):
        serial=identity(adb,transport)
        if serial and (not cfg.get("serial") or cfg["serial"]==serial):
            return transport, serial
    raise RuntimeError("暂时连不上汉王来启动蓝牙组件。重启汉王后，请先连一次 USB，或开启已配对的无线调试，再重新打开蓝牙启动器。")

def provision(adb,cfg):
    transport, serial=target(adb,cfg)
    cmd=[adb,"-s",transport]
    def shell(script, seconds=8):
        return sp.check_output(cmd+["shell",script],text=True,timeout=seconds).strip()
    if shell("settings get global bluetooth_on")!="1":
        raise RuntimeError("请开启汉王的蓝牙。")
    cfg={"token":cfg.get("token") or secrets.token_hex(24),"serial":serial,"version":1}
    app=sp.run(cmd+["shell","pm path hanvon.ble"],text=True,capture_output=True,timeout=5)
    if not app.stdout.startswith("package:"):
        sp.run(cmd+["install","-r",str(APK)],check=True,timeout=25)
    shell(f"umask 077; mkdir -p {ANDROID}; chmod 700 {ANDROID}")
    with tempfile.TemporaryDirectory(prefix="hanvon-bt-token-") as tmp:
        token=Path(tmp)/"token"
        token.write_text(cfg["token"]+"\n")
        for path, dest in ((DEX,"pen.dex"),(token,"token")):
            sp.run(cmd+["push",str(path),f"{ANDROID}/{dest}"],check=True,timeout=12,
                   stdout=sp.DEVNULL,stderr=sp.DEVNULL)
    sp.run(cmd+["shell","am","start","-n","hanvon.ble/.Panel","--es","token",cfg["token"]],
           check=True,stdout=sp.DEVNULL,stderr=sp.DEVNULL,timeout=10)
    answer=shell(f"""cd {ANDROID} || exit 1
chmod 600 token pen.dex
if [ -f pipe.pid ]; then
  oldpid=$(cat pipe.pid)
  case "$oldpid" in
    (*[!0-9]*|'') ;;
    (*) if [ -r /proc/$oldpid/cmdline ] && tr '\\000' '\\n' </proc/$oldpid/cmdline | grep -Fxq HanvonPenPipe; then
          printf 'RUNNING\\n'; exit 0
        fi ;;
  esac
fi
CLASSPATH={ANDROID}/pen.dex nohup app_process /system/bin --nice-name=HanvonPenPipe hanvon.bt.PenServer </dev/null >pipe.log 2>&1 &
echo $! >pipe.pid
sleep 1
if kill -0 $(cat pipe.pid) 2>/dev/null; then printf 'RUNNING\\n'; else tail -12 pipe.log; exit 1; fi
""",seconds=8)
    if "RUNNING" not in answer:
        raise RuntimeError("汉王蓝牙取笔组件没有启动。")
    save(cfg)
    return cfg

def attached(cfg, quiet=False):
    env=dict(os.environ,HANVON_BT_TOKEN=cfg["token"])
    p=sp.Popen([str(HOST)],stdout=sp.PIPE,env=env,bufsize=0,
                 stderr=sp.DEVNULL if quiet else None)
    try:
        data=b""
        end=time.monotonic()+22
        while len(data)<len(GREETING):
            left=end-time.monotonic()
            if left<=0 or not select.select([p.stdout],[],[],left)[0]:
                raise RuntimeError("汉王蓝牙手写通道连接超时。")
            chunk=os.read(p.stdout.fileno(),len(GREETING)-len(data))
            if not chunk:
                raise RuntimeError("汉王未打开蓝牙手写通道。")
            data+=chunk
        if data!=GREETING:
            raise RuntimeError("汉王蓝牙手写通道响应异常，请重新启动。")
        return p
    except BaseException:
        if p.poll() is None: p.terminate()
        try: p.wait(timeout=2)
        except sp.TimeoutExpired: p.kill()
        p.stdout.close()
        raise

def start(adb,force_setup=False):
    if not all(x.is_file() for x in (HOST,DEX,APK)):
        raise RuntimeError("蓝牙组件文件不完整。请在项目目录运行 ./build-bluetooth.sh。")
    cfg=config()
    if cfg and not force_setup:
        try:
            return attached(cfg,quiet=True)
        except RuntimeError:
            print("正在检查汉王端的蓝牙组件…",flush=True)
    return attached(provision(adb,cfg))
