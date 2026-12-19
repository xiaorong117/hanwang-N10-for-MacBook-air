# 汉王 N10 mini → MacBook 手写

把汉王 N10 mini 的笔尖和笔尾输入传到 MacBook。可以在原生 macOS 应用里手写，也可以给 Parallels 里的 Windows Office 写批注。另带 Wi-Fi 截屏命令。

平时用 `n10 write` 打开 Mac 上的手写面板，再选择「Mac 应用」或「Parallels Windows」。汉王默认通过 Wi-Fi 连到 Mac。所有连接方式和参数见[终端命令](终端命令.md)。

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
./Mac终端脚本/n10 write
```

让汉王和 Mac 连到同一 Wi-Fi，在汉王「开发者选项 → 无线调试」中按提示配对。要写到 Mac Word，首次使用时在「系统设置 → 隐私与安全性 → 辅助功能」中允许「汉王 Mac 手写」。在面板里选「Mac 应用」，回到 Word「绘图」里选好笔即可。若 Word 在另一块屏幕，用面板的两个定位按钮框选 Word 白页。

要写到 Windows Word 或 PowerPoint，先让 Parallels 的 `Windows 11` 虚拟机保持运行且已登录，再从面板选「Parallels Windows」。也可以用 `./Mac终端脚本/n10 windows` 单独启动 Windows 手写面板。[双击启动](双击启动) 文件夹里有 Wi-Fi 和 USB 的手写面板启动器。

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

屏幕定位、笔尖灵敏度和橡皮擦见[使用说明](使用说明.md)。
