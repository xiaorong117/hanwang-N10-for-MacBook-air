#!/usr/bin/env python3
"""Save one screenshot from the paired N10 over Android wireless debugging."""
import argparse
from datetime import datetime
import os
from pathlib import Path
import shutil
import struct
import subprocess as sp
import sys
import tempfile

from hanvon_wifi import choose

PNG_SIGNATURE = b"\x89PNG\r\n\x1a\n"
PNG_END = b"\x00\x00\x00\x00IEND\xaeB\x60\x82"
DEFAULT_DIR = Path.home() / "Desktop" / "汉王截屏"


def capture(adb, target):
    proc = sp.run([adb, "-s", target, "exec-out", "screencap", "-p"],
                  capture_output=True, timeout=20)
    if proc.returncode:
        reason = proc.stderr.decode("utf-8", errors="replace").strip()
        raise RuntimeError("未能截屏。请确认汉王仍在同一网络且无线调试已开启。" +
                           (f"\n{reason}" if reason else ""))
    image = proc.stdout
    if (len(image) < 33 or not image.startswith(PNG_SIGNATURE)
            or image[12:16] != b"IHDR" or not image.endswith(PNG_END)):
        raise RuntimeError("汉王没有返回完整的 PNG。请点亮屏幕后再试。")
    width, height = struct.unpack_from(">II", image, 16)
    if not width or not height:
        raise RuntimeError("汉王返回了无效的图片尺寸。")
    return image, width, height


def save_image(directory, data):
    directory.mkdir(parents=True, exist_ok=True)
    label = datetime.now().strftime("汉王_%Y-%m-%d_%H-%M-%S")
    with tempfile.NamedTemporaryFile(dir=directory, prefix=".capture-", delete=False) as tmp:
        pending = Path(tmp.name)
        try:
            tmp.write(data)
            tmp.close()
            index = 1
            while True:
                suffix = "" if index == 1 else f"_{index}"
                file = directory / f"{label}{suffix}.png"
                try:
                    os.link(pending, file)
                    return file
                except FileExistsError:
                    index += 1
        finally:
            pending.unlink(missing_ok=True)



def copy_image(file):
    script = """on run argv
    set imageFile to POSIX file (item 1 of argv)
    set the clipboard to (read imageFile as «class PNGf»)
end run"""
    proc = sp.run(["/usr/bin/osascript", "-e", script, str(file)],
                  capture_output=True, text=True, timeout=10)
    if proc.returncode:
        raise RuntimeError(f"PNG 已保存，但没有复制到剪贴板：{file}")

def main():
    parser = argparse.ArgumentParser(prog="n10 shot", description="经 Wi-Fi 截取汉王 N10 当前画面。")
    parser.add_argument("--dir", type=Path, default=DEFAULT_DIR,
                        help="保存目录，默认是 Mac 桌面上的「汉王截屏」")
    parser.add_argument("--show", action="store_true", help="截屏后在 Finder 中指出保存的位置")
    parser.add_argument("--clipboard", action="store_true", help="保存后把 PNG 图片复制到 Mac 剪贴板")
    args = parser.parse_args()
    adb = shutil.which("adb")
    if not adb:
        raise RuntimeError("Mac 上找不到 Android 平台工具。")
    target = choose(adb)
    data, width, height = capture(adb, target)
    file = save_image(args.dir.expanduser().resolve(), data)
    print(f"已保存：{file}\n尺寸：{width} × {height}", flush=True)
    if args.clipboard:
        copy_image(file)
        print("图片已复制到 Mac 剪贴板。", flush=True)
    if args.show:
        sp.run(["open", "-R", str(file)], check=False)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print("\n已取消。", file=sys.stderr)
        sys.exit(1)
    except sp.TimeoutExpired:
        print("截屏超时。请检查汉王的 Wi-Fi 和无线调试。", file=sys.stderr)
        sys.exit(1)
    except (OSError, EOFError, RuntimeError) as error:
        print(f"截屏失败：{error}", file=sys.stderr)
        sys.exit(1)
