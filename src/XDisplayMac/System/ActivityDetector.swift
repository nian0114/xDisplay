import AppKit
import CoreGraphics
import Foundation
import IOKit
import IOKit.pwr_mgt
import XDisplayCore

/// macOS 原生在座活跃检测器：
/// - 键鼠操作：读取 IOKit `IOHIDSystem` 的 `HIDIdleTime`（回退 `CGEventSource`），仅获取距上次输入的空闲秒数，无需辅助功能或输入监控权限。
/// - 视频播放：查询 `IOPMCopyAssertionsByProcess` 中非本进程且非系统守护进程的防显示休眠断言（`PreventUserIdleDisplaySleep` / `NoDisplaySleepAssertion`），无需屏幕录制权限。
final class SystemActivityDetector: ActivityDetector {
    /// 表示视频播放 / 演示 / 会议共享的防显示休眠断言类型（不含仅阻止系统睡眠的纯音乐断言）。
    static let videoAssertionTypes: Set<String> = [
        kIOPMAssertionTypePreventUserIdleDisplaySleep as String,
        kIOPMAssertionTypeNoDisplaySleep as String,
    ]

    /// 不视为用户观影的低层系统守护进程名（小写匹配）。
    private static let ignoredDaemons: Set<String> = [
        "powerd", "windowserver", "loginwindow", "hidd", "apsd",
        "corebrightnessd", "screensaverengine", "lockscreen",
    ]

    func currentActivity() -> ActivityStatus {
        ActivityStatus(idleSeconds: Self.hidIdleSeconds(), videoApp: Self.activeVideoApp())
    }

    // MARK: - 键鼠空闲时长

    static func hidIdleSeconds() -> TimeInterval? {
        if let ioKitIdle = ioKitHIDIdleSeconds() {
            return ioKitIdle
        }
        return cgEventIdleSeconds()
    }

    private static func ioKitHIDIdleSeconds() -> TimeInterval? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOHIDSystem"))
        guard service != IO_OBJECT_NULL else { return nil }
        defer { IOObjectRelease(service) }
        guard let prop = IORegistryEntryCreateCFProperty(service, "HIDIdleTime" as CFString, kCFAllocatorDefault, 0)?.takeRetainedValue() else {
            return nil
        }
        if let n = prop as? NSNumber {
            return max(0, TimeInterval(n.uint64Value) / 1_000_000_000.0)
        }
        if let data = prop as? Data, data.count == MemoryLayout<UInt64>.size {
            let nanos = data.withUnsafeBytes { $0.load(as: UInt64.self) }
            return max(0, TimeInterval(nanos) / 1_000_000_000.0)
        }
        return nil
    }

    private static func cgEventIdleSeconds() -> TimeInterval? {
        let events: [CGEventType] = [
            .mouseMoved, .leftMouseDown, .rightMouseDown, .otherMouseDown,
            .scrollWheel, .keyDown, .flagsChanged,
        ]
        let values = events.map { CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: $0) }
            .filter { $0.isFinite && $0 >= 0 }
        return values.min()
    }

    // MARK: - 视频播放检测（防显示休眠断言）

    static func activeVideoApp() -> String? {
        var unmanaged: Unmanaged<CFDictionary>?
        guard IOPMCopyAssertionsByProcess(&unmanaged) == kIOReturnSuccess,
              let dict = unmanaged?.takeRetainedValue() as? [AnyHashable: Any] else {
            return nil
        }
        return parseVideoApp(from: dict, excludingPID: ProcessInfo.processInfo.processIdentifier) { pid, processName in
            resolveAppName(pid: pid, fallbackProcessName: processName)
        }
    }

    /// 纯函数解析断言表，便于单元测试直接验证。
    static func parseVideoApp(
        from assertionsByProcess: [AnyHashable: Any],
        excludingPID selfPID: pid_t,
        appNameResolver: (pid_t, String?) -> String
    ) -> String? {
        var matched: [(pid: pid_t, name: String)] = []
        for (rawPID, rawList) in assertionsByProcess {
            guard let pid = extractPID(rawPID), pid != selfPID,
                  let list = rawList as? [[String: Any]] else { continue }
            for entry in list {
                guard let type = entry[kIOPMAssertionTypeKey as String] as? String,
                      videoAssertionTypes.contains(type) else { continue }
                if let level = (entry[kIOPMAssertionLevelKey as String] as? NSNumber)?.intValue, level <= 0 {
                    continue
                }
                let procName = entry["Process Name"] as? String ?? entry["AssertName"] as? String
                let rawName = appNameResolver(pid, procName)
                let normalized = normalizeAppName(rawName)
                if ignoredDaemons.contains(normalized.lowercased()) { continue }
                matched.append((pid, normalized))
                break
            }
        }
        // 优先返回有清晰应用名的匹配项，其次返回空串表示未知进程的防显示休眠断言。
        if let named = matched.sorted(by: { $0.pid < $1.pid }).first(where: { !$0.name.isEmpty }) {
            return named.name
        }
        return matched.isEmpty ? nil : ""
    }

    private static func extractPID(_ key: AnyHashable) -> pid_t? {
        if let n = key as? NSNumber { return pid_t(n.int32Value) }
        if let s = key as? String, let v = Int32(s) { return pid_t(v) }
        return nil
    }

    private static func resolveAppName(pid: pid_t, fallbackProcessName: String?) -> String {
        if let running = NSRunningApplication(processIdentifier: pid),
           let name = running.localizedName, !name.isEmpty {
            return name
        }
        var buf = [CChar](repeating: 0, count: 256)
        if proc_name(pid, &buf, UInt32(buf.count)) > 0 {
            let name = String(cString: buf)
            if !name.isEmpty { return name }
        }
        return fallbackProcessName ?? ""
    }

    /// 把常见浏览器/渲染子进程名称规整为易读的应用名。
    static func normalizeAppName(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }
        let lower = trimmed.lowercased()
        if lower.hasPrefix("com.apple.webkit.") { return "Safari" }
        if lower.hasPrefix("google chrome") { return "Google Chrome" }
        if lower.hasPrefix("microsoft edge") { return "Microsoft Edge" }
        if lower.hasPrefix("brave browser") { return "Brave Browser" }
        if lower.hasPrefix("arc helper") || lower == "arc" { return "Arc" }
        if lower.hasPrefix("firefox") || lower == "plugin-container" { return "Firefox" }
        if lower.hasPrefix("electron helper") { return "Electron" }
        if let range = trimmed.range(of: " Helper") {
            let prefix = String(trimmed[..<range.lowerBound]).trimmingCharacters(in: .whitespaces)
            if !prefix.isEmpty { return prefix }
        }
        return trimmed
    }
}
