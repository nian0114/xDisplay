# xDisplay

面向 macOS 的**物理屏信号控制、虚拟显示器、防休眠挂机与手机近场自动化**工具，配套 Android 遥控与蓝牙近场传感器客户端。

适合外接多屏办公、合盖后台挂机（屏幕熄灭、任务照跑）、Computer Use / AI 截图验证、离座防窥锁屏与回座自动亮屏恢复的场景。

---

## 功能演示

<p align="center">
  <a href="docs/demo/xdisplay-demo-1080p.mp4">
    <img src="docs/demo/xdisplay-preview.webp" alt="xDisplay 功能演示：双屏亮灭控制、4K 虚拟屏跑 Computer Use、防窥应用锁与蓝牙无感解锁" width="880" />
  </a>
  <br />
  <sub>
    ▶ <a href="docs/demo/xdisplay-demo-1080p.mp4"><b>点击观看 1080p 60fps 高清完整版演示视频（MP4 · 8 MB）</b></a>
  </sub>
</p>

> **典型使用场景**
> - **忘关显示器 / 双主机切信号源**：手机一键断开/恢复指定外接显示器信号，进入硬件级无信号待机（OLED 防烧屏），无需拔线或按 OSD（局域网 / BLE 直连，搭配 Tailscale 等组网即可离家远程控屏）。
> - **关了显示器还想用 Computer Use**：一键「AI 离座挂机」自动复用 4K HiDPI 虚拟屏 + 激活 `PreventSystemSleep` 防休眠 + 断开全部物理屏，真正做到「盖合着、屏黑着、后台 AI 与任务照跑」。
> - **屏幕不够大、AI 截图验证看不到全页**：秒挂 3840×2160 HiDPI 虚拟大屏，给 AI 截图验证、远程桌面（RustDesk / Parsec / Moonlight）或会议共享提供纯净高分画布。
> - **防同事偷看代码 · 蓝牙无感解锁**：离座自动覆盖全屏防窥应用锁（超时自动升级 macOS 系统锁），敲代码/看视频时在座防误锁；走回工位蓝牙自动免密解锁并点亮双屏（目前支持 Android 端，iOS + watchOS 版本规划中）。

---

## 界面预览

### macOS 端

| 显示器总览（物理屏信号 & 虚拟屏） | 场景与快捷键（支持近场离座 / 回座绑定） |
| :---: | :---: |
| ![macOS 显示器总览](docs/screenshots/mac-displays.png) | ![macOS 场景与快捷键](docs/screenshots/mac-scenes.png) |

<details>
<summary>查看更多 macOS 界面（系统偏好 & 权限透明提示）</summary>
<br />
<p align="center">
  <img src="docs/screenshots/mac-settings.png" alt="macOS 系统偏好" width="760" />
</p>
</details>

### Android 配套端

<table>
  <tr>
    <td align="center" width="33%">
      <img src="docs/screenshots/android-control.png" alt="Android 状态遥控" width="260" /><br />
      <sub><b>状态遥控</b>：外接屏开关、防休眠、应用锁与虚拟屏</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/android-proximity.png" alt="Android 近场自动化" width="260" /><br />
      <sub><b>近场自动化</b>：离座/回座自定义场景与 RSSI 阈值</sub>
    </td>
    <td align="center" width="33%">
      <img src="docs/screenshots/android-devices.png" alt="Android 设备与通道" width="260" /><br />
      <sub><b>设备与通道</b>：局域网优先自动容灾 / 强制 BLE</sub>
    </td>
  </tr>
</table>

---

## 核心功能

### 显示器与虚拟屏
- **物理屏信号开关**：通过软件直接断开 / 恢复外接显示器信号（让显示器进入无信号待机，无需拔线），支持在场景中控制内建屏或指定自定义屏幕。
- **虚拟显示器管理**：自定义分辨率、刷新率与 HiDPI 创建并挂载虚拟屏；离座场景自动**复用已有虚拟屏**（不重复新建），回座时仅停用由场景自动启用的虚拟屏，不误关用户原本开启的虚拟屏。
- **防零输出 & 断屏找回**：阻止会导致「没有任何可用画面」的误操作；断开记录持久化到本地，正常退出 / 重启后自动恢复或保留恢复入口；锁屏 / DarkWake 期间若恢复失败，会在唤醒或系统解锁后自动补恢复。

### 防休眠与双模式锁屏
- **防休眠断言**：优先使用 `PreventSystemSleep` 电源断言（兼容合盖接电源 + 外接物理屏全断时的后台挂机），支持常驻或定时释放，也支持物理屏恢复后延迟自动释放。
- **双模式锁屏**：
  - **xDisplay 应用锁**：全屏防窥遮罩，支持应急快捷键解除、蓝牙靠近免密撤除，以及超时自动升级为 macOS 系统锁。
  - **macOS 原生系统锁**：直接锁定会话（需 Touch ID / Apple Watch / 密码解锁）。

### 场景宏与全局快捷键
- 内置 **「AI 离座挂机」** 与 **「办公恢复模式」**，所有默认与自定义场景均支持自由编辑、增删步骤与排序。
- 使用 Carbon `RegisterEventHotKey` 注册全局快捷键，**无需辅助功能权限**。

### 手机远程控制 & 蓝牙近场自动化（Android 配套）
- **双通道加密通信**：局域网 WebSocket（Bonjour / NSD 自动发现）优先、弱网自动切 BLE GATT；扫码通过 X25519 协商独立密钥，报文使用 AES-256-GCM 端到端加密并防重放。
- **蓝牙近场联动**：Mac 作为 BLE 外设广播（含 16-bit 发现 UUID `0x7A1C`），手机实时上报 RSSI：
  - 离开（断连或信号低于离开阈值，含 10 dBm 滞回与可调防抖）→ 自动执行自定义离座场景或默认断屏锁屏；
  - 回座（连续 3 次高于靠近阈值）→ 自动执行自定义回座场景、恢复显示或免密解除应用锁。
- **Mac 活跃防误锁**：检测到键鼠近期活跃（支持静置倒计时）或正在播放视频（防显示休眠断言）时暂缓离座断屏与锁屏，避免手机拿走但人仍在电脑前时误锁。

---

## 系统要求

| 端 | 最低版本 | 说明 |
|---|---|---|
| **macOS** | macOS 14.0+ | Universal 通用二进制（Apple Silicon & Intel） |
| **Linux 预览版** | Python 3.9+、GTK 4、systemd-logind | X11、GNOME Wayland、KDE Wayland，见 [Linux 使用说明](docs/dev/linux.md) |
| **Android** | Android 9.0+（API 28） | 需支持 BLE（用于近场自动化与蓝牙控制） |

---

## 下载与安装

前往本仓库的 **Releases** 页面下载最新版本：

### macOS
- 下载 `xDisplay-<tag>-macos.dmg`（或 `xDisplay-<tag>-macos.zip`），将 `xDisplay.app` 拖入 `/Applications`。
- 由于默认使用 **Ad-hoc 签名**（未购买 Apple Developer 证书公证），首次打开如遇到系统提示「无法验证开发者」或「已损坏」，在终端执行以下命令移除隔离属性后即可正常打开：
  ```bash
  xattr -cr /Applications/xDisplay.app
  ```
- 首次启动请按提示授予 **蓝牙** 与 **本地网络** 权限（仅用于手机遥控与近场联动）。

### Android
- 下载 `xDisplay-<tag>-android.apk` 直接安装。
- 默认使用 Android **Debug 签名**（R8 混淆压缩优化），无需额外签名即可直接安装使用。
  > 若未配置固定签名密钥，通过 GitHub Actions 新打的跨版本安装包若提示「签名冲突」，先卸载旧版再安装新版即可。
- 在 Mac 端打开 xDisplay →「设备与通道」生成配对二维码，用手机端扫码完成配对。

---

## 本地构建与测试

### 环境依赖
- **macOS 端**：Xcode 15+、[XcodeGen](https://github.com/yonaskolb/XcodeGen)（`brew install xcodegen`）
- **Android 端**：JDK 17+、Android SDK（`compileSdk 36`，可通过 `ANDROID_HOME` 或 `src/android/local.properties` 指定）

### 常用命令

根目录提供统一构建脚本 `scripts/build.sh`：

```bash
# 同时构建 macOS 与 Android（Debug）→ dist/
scripts/build.sh all

# 构建 Release 包（macOS Release + Android R8 压缩包，默认 Debug 签名可直接安装）
scripts/build.sh --release all

# 单独构建
scripts/build.sh mac       # → dist/macos/xDisplay.app
scripts/build.sh android   # → dist/android/xDisplay-debug.apk

# 运行全量单元测试（Swift 核心库 + macOS 应用测试 + Android JVM 测试）
scripts/build.sh test

# 清理构建产物
scripts/build.sh clean
```

---

## 持续集成与自动发版（GitHub Actions）

分支推送和 Pull Request 会触发 [CI](.github/workflows/ci.yml)，并行运行 macOS、Android 和 Linux 测试。Android 同时构建 Debug APK。[Linux 工作流](.github/workflows/linux.yml) 在 Ubuntu 24.04 上构建并安装 Debian 包，测试安装后的模块。通过后可从 Actions 的 `linux-artifacts` 下载测试包。

仓库已内置 [.github/workflows/release.yml](.github/workflows/release.yml)，**零配置即可自动构建并发布 Release**：

1. **推送 Tag 触发（推荐）**：
   ```bash
   git tag v1.6.0
   git push origin v1.6.0
   ```
   - 并行测试并构建 macOS Universal（`.dmg` + `.zip`）、Android（`.apk`）和 Linux（`.deb`）。
   - Linux 包版本取自标签，预发布标签如 `v1.6.0-beta.1` 对应 `1.6.0~beta.1`，可升级到正式版。
   - 自动生成 `SHA256SUMS.txt` 与变更说明并发布到 GitHub Releases（含 `-` 后缀如 `v1.6.0-beta.1` 会自动标记为 Pre-release）。
2. **网页手动触发**：进入 GitHub 仓库 `Actions` → `Release` → `Run workflow`，可自定义 Tag、勾选 Pre-release 或 Draft。

> **关于签名**：默认不配置任何 Secret 即可直接发版（macOS 为 Ad-hoc 签名，Android 为默认 Debug 签名，均可直接安装）。如果后续希望改为固定签名或公证，可在仓库 `Settings → Secrets and variables → Actions` 按需添加：
> - **Android 固定签名（可选）**：`ANDROID_KEYSTORE_BASE64`、`ANDROID_KEYSTORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD`
> - **macOS Developer ID 签名 / 公证（可选）**：`MACOS_CERTIFICATE_BASE64`、`MACOS_CERTIFICATE_PASSWORD`、`MACOS_SIGNING_IDENTITY`（及可选 `APPLE_ID`、`APPLE_APP_PASSWORD`、`APPLE_TEAM_ID`）

---

## 项目结构

```text
.
├── .github/workflows/release.yml   # GitHub Actions 自动测试与发版工作流
├── scripts/build.sh                # 本地一键构建与测试脚本
├── docs/
│   ├── PROTOCOL.md                 # Mac ↔ 手机/手表 加密通信与近场协议规范
│   └── fixtures/                   # Swift / Kotlin 跨端一致性测试向量
├── prototype/                      # 交互原型与设计说明
└── src/
    ├── project.yml                 # XcodeGen 工程定义
    ├── XDisplayCore/               # Swift 核心状态机、场景/近场引擎与协议库
    ├── XDisplayMac/                # macOS SwiftUI 应用与系统适配层
    ├── XDisplayMacTests/           # macOS 应用测试
    ├── Tools/XDisplayTestClient/   # 命令行联调客户端
    └── android/                    # Android 客户端（:protocol / :client / :app）
```

更多架构细节、私有 API 说明与联调方式见 [src/README.md](src/README.md) 与 [docs/PROTOCOL.md](docs/PROTOCOL.md)。

---

## 注意事项

- 显示器信号开关与虚拟屏依赖 macOS 私有接口（`CGSConfigureDisplayEnabled`、`CGVirtualDisplay`），因此应用仅通过 GitHub Releases 分发，不上架 Mac App Store。
- 物理屏断开配置仅在当前登录会话生效（`.forSession`），注销或重启后系统会自动恢复所有显示器。
- 仅含 `⌥` 或 `⌥⇧` 修饰键的全局快捷键在部分 macOS 15+ 环境下可能被系统拦截，如无响应建议改用包含 `⌃` 或 `⌘` 的组合键。

---
Community: [LINUX DO](https://linux.do/)
