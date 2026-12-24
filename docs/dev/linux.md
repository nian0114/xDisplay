# Linux 桌面版 0.2.0

在 Debian 12 或 Ubuntu 24.04 仓库根目录执行以下命令。构建使用 dpkg-deb，运行需要普通用户的桌面会话和 systemd-logind。

```sh
sh src/XDisplayLinux/build-deb.sh
sudo apt install ./dist/xdisplay-linux.deb
xdisplay
```

## 桌面支持

| 桌面 | 显示控制 | 限制 |
| --- | --- | --- |
| GNOME Wayland | Mutter DisplayConfig 和 PipeWire 虚拟屏 | 建议首选。输出集合匹配时尝试恢复原布局，缩放依赖系统可用模式 |
| KDE Wayland | kscreen-doctor 和 KWin VirtualOutput | 实验性，需要提供相应 D-Bus 接口的 KWin 和 kscreen-doctor，刷新率由系统决定 |
| X11 | XRandR | 尝试恢复分辨率和位置，不支持动态创建虚拟屏 |

GNOME 用 GStreamer 在本机接收虚拟输出并丢弃画面。桌面可能显示屏幕共享指示器。多屏、高分辨率和高刷新率会增加开销。禁用虚拟屏前需保留至少一个活动输出。

## 场景和恢复

- `xdisplay away` 请求防休眠、挂载或复用虚拟屏、停用外接屏并锁屏。GNOME 默认在没有配置时创建 1920×1080 虚拟屏。默认保留内建屏，可在场景编辑器中添加断开内建屏步骤。
- `xdisplay back` 执行办公恢复模式。默认恢复本应用停用的物理输出，释放自动挂载的虚拟屏和自动申请的防休眠。手动开启的状态保留。
- `xdisplay lock` 执行默认锁屏。应用遮罩仅提供防窥，其他窗口、系统快捷键和桌面切换可能绕开遮罩。需要身份认证时选择系统锁。遮罩获得焦点时按 Ctrl+Alt+Esc 或运行 `xdisplay unlock` 可解除遮罩。系统锁只能在系统内解锁。
- GNOME 可在场景编辑器录制全局快捷键，录制时按退格清除。其他桌面可在系统快捷键设置绑定 `xdisplay <场景 ID>`。
- 桌面支持 StatusNotifierItem 时关闭窗口可驻留托盘。退出程序会结束虚拟屏并释放防休眠。合盖行为受系统策略影响。

默认状态目录为 `~/.local/state/xdisplay/`，可用 XDG_STATE_HOME 指定上级目录。outputs.json 按接口名记录断屏信息，重启后可执行回座场景，拔出的显示器接回后可重试。settings.json 保存场景和设备元数据，密钥保存在 Secret Service。

## Android 配对与近场

在连接页开启远控，再点击局域网旁的加号。手机与电脑连接可信的同一局域网，使用现有 Android 客户端扫码或通过 Avahi 发现后输入配对码。多网卡环境需检查二维码显示的地址。默认端口 8420，被占用时查看连接页。配对码有效期五分钟，错误五次失效。协议见 [v1 说明](../PROTOCOL.md)。

蓝牙需 BlueZ 和支持 LE 外设广播的适配器。先配对再打开蓝牙和近场自动化。默认离开阈值比靠近阈值低 10 dBm，心跳超时五秒后进入防抖。连续三次强信号触发回座。活动保护依赖桌面空闲接口和 MPRIS 媒体状态，无法读取空闲时间时暂缓离座。

## 验收

执行 `python3 -B -m unittest discover src/XDisplayLinux`。真机测试优先使用 GNOME Wayland，先保证有可用的恢复通道。

1. 测试每个物理输出的开关、热插拔、最后一个输出保护与原布局恢复。
2. 测试虚拟屏挂载、离座复用、关闭物理输出、回座恢复、锁屏解锁和防休眠释放。
3. Android 扫码配对，检查状态推送、远程命令、断开 Wi-Fi 后 BLE 接管和解除配对。
4. 测试离座防抖、键鼠与媒体播放暂缓、回座解除遮罩，以及系统锁保持锁定。
