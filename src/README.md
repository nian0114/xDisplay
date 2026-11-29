# xDisplay · 源码

## 目录

| 路径 | 说明 |
|---|---|
| `XDisplayCore/` | Swift Package，含两个库：`XDisplayProtocol`（跨平台线上协议，iOS / watchOS 共用）与 `XDisplayCore`（状态机、场景引擎、近场引擎、配对与命令路由、局域网服务），不依赖 UI，`swift test` 即可运行 |
| `XDisplayMac/` | macOS 应用。SwiftUI 界面 + 系统适配层（`System/`） |
| `XDisplayMacTests/` | 应用层测试 |
| `android/` | Android 应用（Kotlin + Jetpack Compose），详见下文「第三阶段」 |
| `Tools/XDisplayTestClient/` | 命令行「假手机」，对着真实运行的 Mac 应用做联调（见下） |
| `project.yml` | XcodeGen 工程描述，`*.xcodeproj` 由它生成，不入库 |

后续阶段的代码按平台新增目录（蓝牙与通信协议、Android、iOS），共用协议在第二阶段确定。

## 一键编译 / 测试

仓库根目录的 `scripts/build.sh` 统一了各端的构建与测试，日志写入 `build/logs/`，失败时自动打印日志末尾：

```sh
scripts/build.sh all               # 构建 macOS 应用 + Android 调试包 → dist/
scripts/build.sh mac               # 只构建 macOS 应用   → dist/macos/xDisplay.app
scripts/build.sh android           # 只构建 Android      → dist/android/xDisplay-debug.apk
scripts/build.sh --release all     # 发布版（Android 发布包未签名，需自行签名）
scripts/build.sh test              # Swift 核心 + Mac 应用 + Android JVM 测试，每次都真实执行
scripts/build.sh clean             # 清理构建产物
scripts/build.sh -v mac            # 显示完整构建输出
```

脚本会自动定位 Android SDK（忽略指向上一级目录的错误 `ANDROID_HOME`），缺少 Xcode / xcodegen / JDK 时给出明确提示。`test` 不会影响正在运行的 xDisplay：测试宿主使用独立的状态目录（`XDISPLAY_STATE_DIR`）。iOS 在第四阶段加入后会并入同一脚本。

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
- 断开信号的配置只在当前登录会话有效（`.forSession`），重启或重新登录后系统会恢复显示器。**应用退出后被断开的屏幕不会自动亮起**，所以：
  - 被断开的屏幕会**立即**写入状态文件；应用重启（甚至被强杀、崩溃）后仍能在列表里看到它们并重新连接，已不可恢复的记录（系统已自行恢复、屏幕已被拔掉）会被忽略。
  - 正常退出、`kill` / `pkill`（SIGTERM / SIGINT / SIGHUP）、关机时，会**先恢复被断开的屏幕，再卸载虚拟屏**。SIGKILL 与崩溃无法拦截，靠上一条兜底。
  - 内建屏断开后可以在总览页、状态栏面板里手动连接回来；手动**断开**内建屏仍然不允许（只能在场景里设置）。
  - 手机可以连接内建屏，但不能断开它。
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

## 第三阶段：Android 应用

目录 `android/`，三个 Gradle 模块：

| 模块 | 内容 | 能否在本机直接测试 |
|---|---|---|
| `:protocol` | 线上协议的 Kotlin 实现（信封加密、X25519 配对、BLE 分片、报文类型），纯 JVM | `./gradlew :protocol:test` |
| `:client` | 传输抽象、`PairingClient`、`MacLink`（双通道监督、退避重连、ack、时钟校正、RSSI 上报），纯 JVM | `./gradlew :client:test` |
| `:app` | Compose 界面、局域网 WebSocket(OkHttp)、NSD 发现、BLE GATT 中心、前台服务、Keystore 保险箱 | 模拟器 / 真机 |

环境：JDK 21、Android SDK（compileSdk 36，minSdk 28）、AGP 8.13、Gradle 8.14、Kotlin 2.2。`local.properties` 里写 `sdk.dir=…`（不入库）。

```sh
cd src/android
./gradlew :protocol:test :client:test        # 54 个 JVM 测试
./gradlew :app:assembleDebug                 # 调试包
./gradlew :app:assembleRelease               # 发布包（R8 混淆，约 5 MB，需自行签名）
python3 scripts/e2e_emulator.py              # 模拟器 + 真实 Mac 应用的端到端回归
```

功能与原型里 iPhone 的三个页面一致：

- **状态遥控**：Mac 状态、外接屏开关、一键断开 / 恢复、防休眠、应用锁 / 系统锁、虚拟屏开关与 1080p / 4K 快速新建、执行场景。
- **近场自动化**：离座 / 回座状态、本机 BLE 信号强度、总开关、触发优先级、离开自动锁屏、靠近阈值、防抖，以及「上报近场信号」「后台保持连接」两个本机开关。
- **设备与通道**：已绑定的 Mac、局域网优先 / 强制 BLE 策略、重新配对、同步状态、忘记这台 Mac。

安全相关：配对密钥由 Android Keystore 里不可导出的 AES 密钥加密后保存；扫码配对会核对二维码里的 Mac 公钥（防中间人）；配对时校验 Mac 的 confirm；设置了 `usesCleartextTraffic` 仅为允许局域网内的 `ws://`，内容已由应用层 AES-GCM 加密。

与 Swift 实现的一致性由共享的测试向量保证：加密向量、配对向量（`docs/PROTOCOL.md`），以及由 Swift 生成、Kotlin 读取的 `docs/fixtures/wire-messages.json`（两端任何一侧改动 JSON 格式都会让对方的测试失败）。

已知限制：

- **BLE 没有在真实硬件上验证过。** 模拟器没有蓝牙，开发机上连接的那台真机在测试期间没有完成开机。`BleGattTransport` 只做过编译与代码审查，分片与消息处理由 JVM 测试覆盖。第一次在真机上跑通前，请把它视为未验证。
- 原型里「生效条件」（仅在指定 Wi-Fi / 时间段内生效）在原型中也是占位开关，没有实现。
- 手动输入配对码依赖 Bonjour 发现，模拟器的 NAT 网络不转发 mDNS，所以这条路径没有实测；扫码 / 深链路径已实测。
- 只支持绑定一台 Mac。
- Android 14+ 对前台服务有限制：「后台保持连接」只能在用户打开应用时开启。

## 场景动作：内建屏与自定义屏幕

自定义场景除了「断开 / 恢复全部外接屏」「挂载 / 停用挂机虚拟屏」，还可以：

- **断开 / 连接内建屏幕**：笔记本自带屏。合盖状态下系统不列出内建屏，该步骤会被跳过并记入日志。
- **断开 / 连接自定义屏幕**：在场景里勾选具体的屏幕（内建屏、外接屏、虚拟屏均可，可多选）；至少勾选一块才能创建。目标按屏幕 ID 保存，屏幕被拔掉后该步骤跳过，文案显示「已移除的屏幕」。

安全规则：

- 手动开关、手机遥控仍然不能动内建屏，只有场景里用户明确勾选时才会操作。
- 任何会让 Mac 没有画面输出的断开都会被拒绝（至少保留一块屏幕或一块虚拟屏）。
- 兜底：内建屏被断开后，如果外接屏被拔掉导致没有任何可用屏幕，xDisplay 会自动恢复内建屏。
- 旧版本保存的场景（动作是字符串）可以直接读取；带目标的动作保存为 `{"key":"custom-off","targets":[…]}`。

**未在真机验证：** 断开内建屏依赖系统私有接口 `CGSConfigureDisplayEnabled`。逻辑和兜底由 21 个单元测试（含变异检查）覆盖，但没有在真实笔记本上断开过内建屏。首次使用请保持外接屏连接，并先在一个只含这一步的场景里试一下。

## 全局快捷键

使用 Carbon `RegisterEventHotKey`（不需要辅助功能权限）。注意：

- 仅用 ⌥ 或 ⌥⇧ 作修饰键的组合（默认的 ⌥⇧A、⌥⇧B 与应急解除键 ⌥Esc 都属于这一类），在 macOS 15 起的部分版本上**可能注册成功但按下无反应**，各版本表现不一。录制到这类组合时会提示；若按下没反应，请改用带 ⌃ 或 ⌘ 的组合（如 ⌃⌥A）。
- 注册失败（组合键被系统或其他应用占用）时，场景卡片上会显示红色「未生效」标记。
- 同时运行多个 xDisplay 实例会互相抢占快捷键，只有先启动的那个生效。

端到端自检（Debug 构建）：

```sh
XDISPLAY_STATE_DIR=/tmp/xd-hk build/Build/Products/Debug/xDisplay.app/Contents/MacOS/xDisplay --hotkey-test
```

使用合成键盘事件走完「录制 → 保存 → 注册 → 触发 → 清除 / 总开关 / Esc 取消」，只用无副作用的场景，不动显示器。加上 `--real-keys` 会再向系统发送真实按键（F19），逐一检查 ⌘⇧、⌃⌥、⌥⇧、⌥ 这几类修饰键的热键是否真的被系统交付。**对照组 ⌘⇧ 必须触发，结果才有效**：在无法发送按键的环境（例如部分远程 / 沙盒会话）里四项都会显示未触发，请在本机的「终端」里运行。

## 场景的编辑与删除

所有场景（包括默认的「AI 离座挂机」「办公恢复模式」）都可以编辑和删除：

- **编辑**：名称、图标、步骤（增删、排序、屏幕目标）与快捷键；场景正在执行时不能编辑或删除。默认场景里原本专用的「锁定屏幕」「延迟释放防休眠」现在对所有场景开放。
- **删除**：删除前会确认。默认场景被删除后，列表右上角会出现「恢复默认场景」，只找回已删除的，不会覆盖你对其他场景做的修改；若默认快捷键已被别的场景占用，恢复出来的场景不带快捷键。
- **保存格式**：状态文件新增 `scenesVersion`。2 以上表示保存的场景列表就是全部（删除、修改后重启不会被代码里的默认值补回来）。早期版本的文件（没有该字段）会在首次启动时自动迁移，已有的自定义场景、虚拟屏、快捷键都保留。

## 第一阶段范围

已完成：物理屏信号开关、虚拟屏、防休眠（含定时）、应用锁 / 系统锁与超时升级、场景（内置 + 自定义）与全局快捷键、状态栏面板、事件日志、系统偏好。


