# 汉王 N10 mini → MacBook 手写

把汉王 N10 mini 的笔尖和笔尾输入传到 MacBook。可以在原生 macOS 应用里手写，也可以给 Parallels 里的 Windows Office 写批注。另带 Wi-Fi 截屏命令。

| 用途 | 启动命令 | 说明 |
| --- | --- | --- |
| Mac 原生手写 | `./Mac终端脚本/n10 ink mac` | Wi-Fi 下的 Mac Word，包括放在副屏时 |
| Parallels 里的 Windows 手写 | `./Mac终端脚本/n10 ink wifi` | Windows PowerPoint 和 Word |
| Wi-Fi 截屏 | `./Mac终端脚本/n10 shot --show` | 保存到桌面并在 Finder 中指向新文件 |

Mac 版默认用鼠标画笔模式。压感和笔尾需要目标应用支持实验数位笔模式。Windows 模式也可使用 `usb` 或实验性的 `bt`；蓝牙在连续书写时延迟较明显。

## 安装和启动

在 Mac 上安装 Python 3 和 Android Platform Tools（ADB）。构建 Mac 应用还需要 Xcode 命令行工具。用 Homebrew 时，可以运行：

```sh
brew install python
brew install --cask android-platform-tools
xcode-select --install
```

克隆到桌面。Windows 版需要让 Parallels 访问 Mac 的共享桌面，并在 Parallels 中使用名为 `Windows 11` 的虚拟机。

```sh
cd ~/Desktop
git clone https://github.com/xiaorong117/hanwang-N10-for-MacBook-air.git
cd hanwang-N10-for-MacBook-air
./build-mac.sh
./Mac终端脚本/n10 ink mac
```

让汉王和 Mac 连到同一 Wi-Fi，在汉王「开发者选项 → 无线调试」中按提示配对。首次启动 Mac 应用时，在「系统设置 → 隐私与安全性 → 辅助功能」中允许「汉王 Mac 手写」。然后在 Word「绘图」中选一支笔，在手写面板点击「启用 Mac 手写」。若 Word 在另一块屏幕，用面板的两个定位按钮框选 Word 白页。

Windows 版无需构建 Mac 应用；使用对应的 `n10 ink` 命令或 `.command` 启动器。可用空白 PPT 或 Word 文档试笔。

## 在任意目录运行 `n10`

在仓库目录下运行：

```sh
mkdir -p ~/bin
ln -s "$PWD/Mac终端脚本/n10" ~/bin/n10
```

将下面的设置加入 `~/.zshrc`。如果已有 `compinit`，把 `fpath` 那一行放到原有的 `compinit` 前即可。

```zsh
export PATH="$HOME/bin:$PATH"
fpath=("$HOME/Desktop/hanwang-N10-for-MacBook-air/Mac终端脚本" $fpath)
autoload -Uz compinit
compinit
```

重新打开终端后，运行 `n10 --help`，或在输入 `n10 ` 后按 Tab。

## 构建实验蓝牙组件

仅 Windows 蓝牙模式需要这些组件。安装 JDK 17 或更高版本、Android SDK Platform 30 和 Build Tools 36.0.0 后运行 `./build-bluetooth.sh`。构建脚本会生成 Mac 蓝牙程序、汉王端 APK 和取笔组件。首次配置仍需要通过 USB 或 Wi-Fi 的 ADB 连接汉王。

详见[使用说明](使用说明.md)，包括 Wi-Fi 配对、屏幕定位、笔尖灵敏度、橡皮擦和截屏参数。
