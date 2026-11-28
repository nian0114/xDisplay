# xDisplay · 源码

## 目录

| 路径 | 说明 |
|---|---|
| `XDisplayCore/` | Swift Package，含两个库：`XDisplayProtocol`（跨平台线上协议，iOS / watchOS 共用）与 `XDisplayCore`（状态机、场景引擎、近场引擎、配对与命令路由、局域网服务），不依赖 UI，`swift test` 即可运行 |
| `XDisplayMac/` | macOS 应用。SwiftUI 界面 + 系统适配层（`System/`） |
| `XDisplayMacTests/` | 应用层测试 |
| `Tools/XDisplayTestClient/` | 命令行「假手机」，对着真实运行的 Mac 应用做联调（见下） |
| `project.yml` | XcodeGen 工程描述，`*.xcodeproj` 由它生成，不入库 |

后续阶段的代码按平台新增目录（蓝牙与通信协议、Android、iOS），共用协议在第二阶段确定。

## 构建与运行

```sh
cd src
xcodegen generate
xcodebuild -project XDisplay.xcodeproj -scheme XDisplayMac -derivedDataPath build build
open build/Build/Products/Debug/xDisplay.app
```

测试：

```sh
(cd XDisplayCore && swift test)
xcodebuild -project XDisplay.xcodeproj -scheme XDisplayMac -derivedDataPath build test
```

Debug 构建支持 `xDisplay --snapshot <目录>`：把主窗口各页面渲染成 PNG 后退出，不需要屏幕录制权限，用于对照 `prototype/DESIGN_SPEC.md` 检查界面。

Debug 构建还支持 `xDisplay --selftest`，在真实系统上依次验证虚拟屏、断开 / 恢复一台非主显示器、防休眠断言、应用锁遮罩与热键注册（运行时屏幕会短暂闪动，40 秒看门狗会强制恢复全部显示器）。加 `--only=power` 只测不影响显示的部分。

### 联调远程通道

```sh
cd src
build/Build/Products/Debug/xDisplay.app/Contents/MacOS/xDisplay --print-pairing &   # 输出 PAIRING_URL=...
cd Tools/XDisplayTestClient
swift run xdisplay-testclient discover                    # Bonjour 发现
swift run xdisplay-testclient live-test '<PAIRING_URL>'   # 配对、命令、近场、重放 / 篡改 / 冒充，结束时自动解除配对
```

联调不会改动显示器：近场测试先暂停自动化，结束后恢复。协议细节见 `docs/PROTOCOL.md`。

## 架构

`XDisplayController`（Core）持有全部状态并实现业务规则。它只通过协议访问系统：

| 协议 | macOS 实现 | 依赖 |
|---|---|---|
| `DisplayBackend` | `CGDisplayBackend` | CoreGraphics；断开信号用私有函数 `CGSConfigureDisplayEnabled` |
| `VirtualDisplayBackend` | `CGVirtualDisplayBackend` | 私有类 `CGVirtualDisplay`（桥接头文件声明） |
| `PowerBackend` | `IOKitPowerBackend` | `IOPMAssertion`（公开） |
| `SystemLockBackend` | `SystemLockBackendImpl` | 私有 `SACLockScreenImmediate`，回退 `pmset displaysleepnow` |
| `AppLockPresenter` | `AppLockOverlay` | 每块屏幕一个 shielding 级别的遮罩窗口 |

全局快捷键使用 Carbon `RegisterEventHotKey`，不需要辅助功能权限。

## 已知限制与注意事项

- 使用了私有 API，应用只能在 Mac App Store 之外分发（Developer ID 签名 + 公证）。私有接口在系统升级后可能失效，已通过协议隔离，失败时界面会提示且状态不会被改写。
- 断开信号的配置只在当前登录会话有效（`.forSession`），重启或重新登录后系统会恢复显示器。
- 安全保护：任何会导致「没有任何可用画面输出」的操作（断开最后一块屏、禁用最后一块虚拟屏）会被拒绝。
- 防休眠使用 `PreventUserIdleSystemSleep`，只阻止空闲睡眠。合盖睡眠由硬件触发，只有「接电源 + 外接显示器」的合盖模式下才不会睡眠。
- 物理屏的连接类型（HDMI / DisplayPort）暂显示为「外接」，需要读取 IOKit 传输属性，后续补充。
- 应用锁遮罩上不提供点击解除，只能用应急键或（第二阶段）蓝牙回座解除，否则防窥形同虚设。
- 相对原型的默认值调整：开机自启动默认关闭；应用锁升级系统锁默认 15 分钟，恢复后释放防休眠默认 30 秒（原型为 10 秒和 5 秒的演示值，仍可在偏好中选择）。

## 第二阶段：蓝牙与局域网

- 局域网：Network.framework WebSocket + Bonjour，只接受私有网段来源；首选端口 8420，被占用时自动换端口。
- 蓝牙：Mac 作为 GATT 外设广播，手机 / 手表作为中心连接，自行读取 RSSI 并上报。这样两端都能工作，且不触发系统配对弹窗。
- 配对：X25519 密钥协商 + 6 位配对码确认，每台设备独立的 32 字节密钥，存放在钥匙串；配对码 5 分钟有效、一次使用、错误 5 次作废。
- 通信：AES-256-GCM 加密信封，两个方向使用不同密钥，时间戳窗口 ±60 秒并带随机数防重放。
- 近场：离开防抖 → 联动断屏锁屏；回座需 RSSI 连续 3 次达标；手表 / 手机优先级；局域网断开不算离座。
- 系统偏好里的「允许手机 / 手表连接」可关闭全部监听与广播。

已知限制：BLE 通道在本机只验证到「GATT 服务注册并开始广播」。没有第二台蓝牙设备，端到端连接需要等手机 / 手表端（第三、四阶段）才能验证；分片、命令路由与近场判定已由单元测试和局域网联调覆盖。

## 第一阶段范围

已完成：物理屏信号开关、虚拟屏、防休眠（含定时）、应用锁 / 系统锁与超时升级、场景（内置 + 自定义）与全局快捷键、状态栏面板、事件日志、系统偏好。


