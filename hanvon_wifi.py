"""Discover and pair the N10 through Android's built-in wireless debugging."""
import getpass
import ipaddress
import json
from pathlib import Path
import re
import subprocess as sp
import sys
import time

CONFIG = Path.home() / "Library" / "Application Support" / "HanvonPptInk" / "wifi.json"
MODELS = {"N10", "N10 mini", "N10 MINI"}

def endpoint(value):
    """Only accept an explicit local Wi-Fi host and port."""
    try:
        raw_host, raw_port = value.strip().rsplit(":", 1)
        host = ipaddress.IPv4Address(raw_host)
        port = int(raw_port)
        if not (host.is_private or host.is_link_local) or host.is_loopback or host.is_unspecified:
            raise ValueError
        if not 1024 <= port <= 65535:
            raise ValueError
        return f"{host}:{port}"
    except ValueError:
        raise RuntimeError("请填写汉王显示的局域网 IP 和端口，例如 192.168.1.23:37159。") from None

def load():
    try:
        data = json.loads(CONFIG.read_text())
        if isinstance(data, dict):
            return data
    except (OSError, ValueError):
        pass
    return {}

def save(data):
    CONFIG.parent.mkdir(parents=True, exist_ok=True)
    tmp = CONFIG.with_suffix(".tmp")
    tmp.write_text(json.dumps(data, ensure_ascii=False))
    tmp.replace(CONFIG)

def call(adb, *args, timeout=7, secret=None):
    run = sp.run([adb, *args], input=secret, text=True, capture_output=True, timeout=timeout)
    return run.returncode, (run.stdout + run.stderr).strip()

def rows(adb):
    _, listing = call(adb, "devices", "-l")
    for line in listing.splitlines():
        match = re.match(r"^(.+?)\s+device(?:\s+(.*))?$", line)
        if match:
            yield match[1], any(s.startswith("usb:") for s in (match[2] or "").split())

def identity(adb, transport):
    try:
        code, result = call(adb, "-s", transport, "shell", "getprop ro.product.model; getprop ro.serialno")
    except sp.TimeoutExpired:
        return None
    data = result.splitlines()
    if code == 0 and len(data) == 2 and data[0].strip() in MODELS:
        serial = data[1].strip()
        if re.fullmatch(r"[a-zA-Z0-9._-]{3,100}", serial):
            return serial
    return None

def pin_from_usb(adb, cfg):
    if cfg.get("serial"):
        return
    devices = [identity(adb, t) for t, usb in rows(adb) if usb]
    known = list({device for device in devices if device})
    if len(known) == 1:
        cfg["serial"] = known[0]
        save(cfg)

def connected(adb, cfg):
    results = []
    for transport, usb in rows(adb):
        if usb:
            continue
        # Ignore local emulators and other non-Wi-Fi ADB transports.
        if ":" not in transport and "._adb-tls-connect._tcp" not in transport:
            continue
        serial = identity(adb, transport)
        if serial and (not cfg.get("serial") or cfg["serial"] == serial):
            results.append((transport, serial))
    if results and len({serial for _,serial in results}) == 1:
        transport, serial = results[0]
        if cfg.get("serial") != serial:
            cfg["serial"] = serial
            save(cfg)
        return transport
    if len(results) > 1:
        raise RuntimeError("检测到多台 N10。请先用 USB 连接你要使用的那台，再启动 Wi-Fi 版。")
    return None

def discover(adb, cfg):
    serial = cfg.get("serial")
    if serial:
        try:
            _, listing = call(adb, "mdns", "services", timeout=4)
        except sp.TimeoutExpired:
            return []
        for line in listing.splitlines():
            p = line.rsplit(None,2)
            if len(p) >= 3 and p[0].startswith(f"adb-{serial}-") and p[1].rstrip(".") == "_adb-tls-connect._tcp":
                try:
                    yield endpoint(p[-1])
                except RuntimeError:
                    pass

def connect(adb, addr):
    try:
        _, result = call(adb, "connect", addr, timeout=7)
    except sp.TimeoutExpired:
        return False
    return result.startswith(("connected to ", "already connected to "))

def choose(adb, force_pair=False):
    cfg = load()
    pin_from_usb(adb,cfg)
    if not force_pair:
        target = connected(adb,cfg)
        if target:
            return target
        for addr in dict.fromkeys(discover(adb,cfg)):
            if connect(adb,addr):
                target = connected(adb,cfg)
                if target:
                    return target
        if cfg.get("address"):
            try:
                addr = endpoint(cfg["address"])
            except (TypeError, RuntimeError):
                addr = None
            if addr and connect(adb,addr):
                target = connected(adb,cfg)
                if target:
                    return target
    if not sys.stdin.isatty():
        raise RuntimeError("没有找到已连上的无线汉王。请双击 Wi-Fi 启动器完成无线配对或填写连接地址。")

    print("\n在汉王的「开发者选项 → 无线调试」中开启无线调试。\n"
          "第一次用输入 1 配对；之前配对过但没有自动连接，输入 2。")
    action = "1" if force_pair else input("选择 1 / 2（直接回车退出）：").strip()
    if action == "1":
        print("\n在汉王上点「使用配对码配对设备」，保持弹窗打开。")
        addr = endpoint(input("配对弹窗里的 IP:端口："))
        code = getpass.getpass("六位配对码：").strip()
        if not re.fullmatch(r"\d{6}",code):
            raise RuntimeError("配对码应是六位数字。")
        rc,result = call(adb,"pair",addr,timeout=20,secret=code+"\n")
        if rc or "Successfully paired" not in result:
            raise RuntimeError("配对失败。请在汉王上重新打开配对弹窗，核对地址、端口和新配对码。")
        print("配对完成。正在发现汉王的无线连接…",flush=True)
        for _ in range(3):
            target = connected(adb,cfg)
            if target:
                return target
            for addr in dict.fromkeys(discover(adb,cfg)):
                if connect(adb,addr) and connected(adb,cfg):
                    return connected(adb,cfg)
            time.sleep(.5)
    elif action != "2":
        raise RuntimeError("已取消无线连接。")

    print("\n回到「无线调试」主页面。这里的连接端口与配对弹窗的端口不同。")
    addr = endpoint(input("无线调试主页面的 IP:端口："))
    if not connect(adb,addr):
        raise RuntimeError("连不上汉王。请确认它已开启无线调试，且与 Mac 在同一个网络。")
    target = connected(adb,cfg)
    if not target:
        raise RuntimeError("无线设备不是已配对的 N10，或尚未配对成功。")
    cfg["address"] = addr
    save(cfg)
    return target
