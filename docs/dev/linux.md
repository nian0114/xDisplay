# Linux 桌面预览版

在 Debian 12 或 Ubuntu 24.04 的仓库根目录运行以下命令。构建需要 dpkg-deb。

```sh
sh src/XDisplayLinux/build-deb.sh
sudo apt install ./dist/xdisplay-linux.deb
xdisplay
```

KDE Wayland 还需安装提供 `kscreen-doctor` 的软件包，如 `libkscreen-bin`。GNOME Wayland 使用 Mutter DisplayConfig，X11 使用 xrandr。请在普通用户的桌面会话内运行。

## 操作

从桌面菜单启动，或将以下命令绑定到桌面快捷键。命令会复用已运行的窗口。

| 命令 | 行为 |
| --- | --- |
| `xdisplay away` | 请求防休眠，保留内建屏或至少一个输出，停用其余外接屏，请求系统锁屏 |
| `xdisplay back` | 恢复本应用停用的输出，成功后释放离座时自动申请的防休眠 |
| `xdisplay lock` | 通过 loginctl 请求锁屏，实际锁定依赖桌面会话支持 |

关闭窗口会释放防休眠。系统策略可能仍允许合盖休眠。断屏记录按接口名存入 `$XDG_STATE_HOME/xdisplay/outputs.json`，默认位于 `~/.local/state/xdisplay/`。重启后可点办公恢复模式，缺失的输出重新接入后可重试。

GNOME 临时将输出横向排列，原布局可能变化。X11 尝试恢复分辨率和位置，失败则请求自动配置。KDE 使用 KScreen 默认配置。

预览版使用 Python 和 GTK 4，独立于 Swift 核心。尚不支持创建虚拟屏、全物理屏关闭、应用锁、托盘、自定义场景和 Android 远控及近场自动化。

## 开发验证

```sh
sudo apt install python3-gi python3-dbus gir1.2-gtk-4.0 x11-xserver-utils
python3 -B -m unittest discover src/XDisplayLinux
python3 -B src/XDisplayLinux/main.py
```
