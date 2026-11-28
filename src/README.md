# xDisplay · 源码

## 目录

| 路径 | 说明 |
|---|---|
| `XDisplayCore/` | Swift Package。状态机、场景引擎、持久化与系统能力协议，不依赖 UI，`swift test` 即可运行 |
| `XDisplayMac/` | macOS 应用。SwiftUI 界面 + 系统适配层（`System/`） |
| `XDisplayMacTests/` | 应用层测试 |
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

## 第一阶段范围

已完成：物理屏信号开关、虚拟屏、防休眠（含定时）、应用锁 / 系统锁与超时升级、场景（内置 + 自定义）与全局快捷键、状态栏面板、事件日志、系统偏好。

留给第二阶段：局域网服务、BLE、配对、近场离座 / 回座联动。Core 已预留 `performAwayAction` / `performReturnAction` 两个入口。
