import ServiceManagement
import SwiftUI
import XDisplayCore
import XDisplayProtocol

struct SettingsView: View {
    @Environment(XDisplayController.self) private var controller
    @State private var recorder = ShortcutRecorder()

    private var s: AppSettings { controller.settings }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text("系统偏好").pageTitle().padding(.bottom, 4)
            Text("运行形态 · 断屏与双模式锁屏策略 · 权限状态").pageDesc().padding(.bottom, 8)

            SectionTitle("运行形态")
            SetGroup {
                toggleRow("开机自启动", "登录后自动启动状态栏与控制服务", \.autostart)
                toggleRow("仅状态栏运行", "隐藏 Dock 图标，减少桌面与程序坞干扰", \.menubarOnly, last: true)
            }

            SectionTitle("断屏与锁屏策略")
            SetGroup {
                toggleRow("断屏自动防休眠", "全部物理屏断开时自动激活防休眠断言", \.autoAwake)
                toggleRow("断屏后自动锁屏", "手动 / 快捷键断开全部物理屏后自动触发锁屏", \.autoLock)
                SetRow(title: "默认锁屏方式",
                       subtitle: s.lockMode == .app ? "xDisplay 应用锁：全屏防窥遮罩，蓝牙靠近免密恢复桌面"
                                                    : "macOS 系统锁：原生安全锁屏，蓝牙靠近仅点亮锁屏界面") {
                    Picker("", selection: binding(\.lockMode)) {
                        Text("xDisplay 应用锁（免密回座）").tag(LockMode.app)
                        Text("macOS 系统锁（原生安全）").tag(LockMode.system)
                    }.labelsHidden().frame(width: 230)
                }
                SetRow(title: "应用锁应急解除键", subtitle: "手机离线或蓝牙异常时，在键盘按下该快捷键直接解除应用锁") {
                    let rec = recorder.target == "appUnlockKey"
                    KeyCap(text: rec ? "按下组合键…" : s.appUnlockKey.display, recording: rec)
                    Button(rec ? "取消" : "录制") { toggleRecord() }.buttonStyle(.xSmall)
                }
                SetRow(title: "应用锁超时升级系统锁（双保险）", subtitle: "应用锁持续超过设定时间仍未回座，自动升级为系统锁") {
                    Picker("", selection: binding(\.appLockEscalate)) {
                        Text("不自动升级").tag(0)
                        Text("10 秒后升级").tag(10)
                        Text("15 分钟后升级").tag(900)
                        Text("30 分钟后升级").tag(1800)
                    }.labelsHidden().frame(width: 150)
                }
                SetRow(title: "恢复后释放防休眠", subtitle: "物理屏恢复连接后，按设定延迟释放自动激活的防休眠", last: true) {
                    Picker("", selection: binding(\.releaseDelay)) {
                        Text("保持不释放").tag(0)
                        Text("5 秒后释放").tag(5)
                        Text("30 秒后释放").tag(30)
                        Text("5 分钟后释放").tag(300)
                    }.labelsHidden().frame(width: 150)
                }
            }

            SectionTitle("权限与系统接口（最小权限透明提示）")
            SetGroup {
                SetRow(title: "屏幕显示控制", subtitle: "用于虚拟屏创建与物理屏信号管理（使用系统显示配置接口，无需额外授权）") {
                    Tag(text: "无需授权", tone: .on)
                }
                SetRow(title: "全局快捷键", subtitle: "使用系统热键注册，不监听键盘输入，无需辅助功能权限") {
                    Tag(text: "无需授权", tone: .on)
                }
                SetRow(title: "键鼠空闲与视频检测", subtitle: "仅读取系统 HID 空闲时长与防显示休眠断言，不监听按键、不录屏") {
                    Tag(text: "无需授权", tone: .on)
                }
                SetRow(title: "本地网络", subtitle: "用于 Bonjour 发现与局域网通信；仅接受私有网段来源") {
                    channelTag(.lan)
                }
                SetRow(title: "蓝牙", subtitle: "用于与手机、手表建立近场感知链路", last: true) {
                    channelTag(.ble)
                }
            }
        }
        .onDisappear { recorder.stop() }
    }

    @ViewBuilder
    private func channelTag(_ c: ChannelKind) -> some View {
        let st = AppEnvironment.shared.hub.status(of: c)
        if !controller.settings.remoteEnabled { Tag(text: "已关闭", tone: .off) }
        else if st.isReady { Tag(text: "运行中", tone: .on) }
        else if case .unavailable = st { Tag(text: "需要授权", tone: .red) }
        else { Tag(text: "启动中", tone: .off) }
    }

    private func toggleRow(_ title: String, _ sub: String, _ kp: WritableKeyPath<AppSettings, Bool>, last: Bool = false) -> some View {
        SetRow(title: title, subtitle: sub, last: last) { XSwitch(isOn: binding(kp)) }
    }

    private func binding<V>(_ kp: WritableKeyPath<AppSettings, V>) -> Binding<V> {
        Binding(get: { controller.settings[keyPath: kp] },
                set: { v in controller.updateSettings { $0[keyPath: kp] = v } })
    }

    private func toggleRecord() {
        if recorder.target != nil { recorder.stop(); return }
        recorder.start(target: "appUnlockKey") { combo in
            guard combo.isValidGlobalShortcut else {
                controller.toast("应急解除键需包含 ⌃、⌥ 或 ⌘ 之一", .warn); return false
            }
            controller.updateSettings { $0.appUnlockKey = combo }
            return true
        }
    }
}
