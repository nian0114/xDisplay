import AppKit
import CoreGraphics
import IOKit.pwr_mgt
import XDisplayCore

/// 基于 CoreGraphics 的物理显示器枚举与信号开关。
///
/// 断开信号使用私有函数 `CGSConfigureDisplayEnabled`（运行时通过 dlsym 查找），
/// 配置只在当前登录会话内生效（`.forSession`），重启或重新登录后系统会恢复显示器。
final class CGDisplayBackend: DisplayBackend {
    /// 由 xDisplay 自己创建的虚拟屏 ID，枚举物理屏时需排除。
    var excludedDisplayIDs: () -> Set<UInt32> = { [] }

    /// 复用的用户活跃断言句柄：用于把系统从 DarkWake / 息屏态唤醒至 FullWake。
    private var userActivityID: IOPMAssertionID = 0

    private typealias ConfigureEnabledFn = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError

    private static let configureEnabled: ConfigureEnabledFn? = {
        guard let h = dlopen(nil, RTLD_NOW), let sym = dlsym(h, "CGSConfigureDisplayEnabled") else { return nil }
        return unsafeBitCast(sym, to: ConfigureEnabledFn.self)
    }()

    /// macOS 在无物理屏输出时自动创建的无头占位虚拟屏（vendor='unkn', model='virt'）。
    /// 它不是真实物理显示器，必须从物理屏枚举中排除，否则会误导「仍有物理屏在线」的保护逻辑。
    static func isSyntheticFallbackDisplay(vendor: UInt32, model: UInt32) -> Bool {
        vendor == 0x756E_6B6E && model == 0x7669_7274
    }

    /// 由 xDisplay 自身创建的虚拟显示器标识（见 `CGVirtualDisplayBackend`）。
    /// 即便存在其他实例创建的虚拟屏，也不应被误识别为物理显示器。
    static func isXDisplayVirtualDisplay(vendor: UInt32, model: UInt32) -> Bool {
        vendor == 0x7878 && model == 0x0001
    }

    deinit {
        if userActivityID != 0 {
            IOPMAssertionRelease(userActivityID)
        }
    }

    func enumerate() -> [PhysicalDisplay] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        let excluded = excludedDisplayIDs()
        return ids.prefix(Int(count))
            .filter { id in
                let vendor = CGDisplayVendorNumber(id)
                let model = CGDisplayModelNumber(id)
                return !excluded.contains(id)
                    && !Self.isSyntheticFallbackDisplay(vendor: vendor, model: model)
                    && !Self.isXDisplayVirtualDisplay(vendor: vendor, model: model)
            }
            .map(Self.describe)
    }

    /// 被断开的屏幕在系统里仍保留着型号等信息但处于离线状态；
    /// 重启或重新登录后它要么已重新上线（无需恢复），要么这个编号已不再对应任何屏幕（厂商号为 unknown）。
    func canRestore(_ display: PhysicalDisplay) -> Bool {
        let id = display.cgID
        guard CGDisplayIsOnline(id) == 0 else { return false }
        return CGDisplayVendorNumber(id) != 0xFFFF_FFFF
    }

    func setEnabled(_ display: PhysicalDisplay, _ enabled: Bool) throws {
        guard let fn = Self.configureEnabled else {
            throw DisplayError.unsupported("系统未提供 CGSConfigureDisplayEnabled")
        }
        if enabled {
            // 在合盖断屏进入 DarkWake（Display is turned off）时，系统占位虚拟屏（unkn/virt）和挂机虚拟屏
            // 仍可能报告 CGDisplayIsAsleep == 0，导致误判为“已唤醒”。
            // 因此恢复物理屏前无条件声明本地用户活跃，确保触发 DarkWake → FullWake；
            // 若当前没有任何物理屏在线，则等待 WindowServer 完成 Did Wake 再提交启用请求。
            declareUserActivity()
            if !hasOnlinePhysicalDisplay() {
                Thread.sleep(forTimeInterval: 0.45)
            }
        }

        do {
            try applyEnabled(fn: fn, displayID: display.cgID, enabled: enabled)
            if enabled {
                try Self.verifyCameOnline(displayID: display.cgID, timeout: 1.0)
            }
        } catch {
            guard enabled else { throw error }
            // WindowServer 在 non-wake 态下会对 Enable 返回 .success 但延后丢弃 hotplug，
            // 通过 verifyCameOnline 兜住后再次声明活跃并等待唤醒完成，补试一次。
            declareUserActivity()
            Thread.sleep(forTimeInterval: 0.6)
            try applyEnabled(fn: fn, displayID: display.cgID, enabled: true)
            try Self.verifyCameOnline(displayID: display.cgID, timeout: 1.2)
        }
    }

    // MARK: -

    private func applyEnabled(fn: ConfigureEnabledFn, displayID: CGDirectDisplayID, enabled: Bool) throws {
        var config: CGDisplayConfigRef?
        let beginErr = CGBeginDisplayConfiguration(&config)
        guard beginErr == .success else {
            throw DisplayError.failed("无法开始显示配置事务（错误码 \(beginErr.rawValue)）")
        }
        let err = fn(config, displayID, enabled)
        guard err == .success else {
            CGCancelDisplayConfiguration(config)
            throw DisplayError.failed("系统拒绝\(enabled ? "恢复" : "断开")该显示器（错误码 \(err.rawValue)）")
        }
        let completeErr = CGCompleteDisplayConfiguration(config, .forSession)
        guard completeErr == .success else {
            throw DisplayError.failed("应用显示配置失败（错误码 \(completeErr.rawValue)）")
        }
    }

    private func declareUserActivity() {
        _ = IOPMAssertionDeclareUserActivity(
            "xDisplay wake display" as CFString,
            kIOPMUserActiveLocal,
            &userActivityID
        )
    }

    private func hasOnlinePhysicalDisplay() -> Bool {
        var count: UInt32 = 0
        guard CGGetOnlineDisplayList(0, nil, &count) == .success, count > 0 else { return false }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return false }
        let excluded = excludedDisplayIDs()
        return ids.prefix(Int(count)).contains { id in
            let vendor = CGDisplayVendorNumber(id)
            let model = CGDisplayModelNumber(id)
            return !excluded.contains(id)
                && !Self.isSyntheticFallbackDisplay(vendor: vendor, model: model)
                && !Self.isXDisplayVirtualDisplay(vendor: vendor, model: model)
                && CGDisplayIsAsleep(id) == 0
        }
    }

    /// 校验物理显示器确实已在 CoreGraphics 中上线。
    /// macOS WindowServer 在 DarkWake / non-wake 态下对 `CGSConfigureDisplayEnabled(..., true)`
    /// 可能返回 `kCGErrorSuccess` 却丢弃热插拔，如果不校验上线状态，上层会误以为恢复成功并抹掉断开记录。
    private static func verifyCameOnline(displayID: CGDirectDisplayID, timeout: TimeInterval) throws {
        if CGDisplayIsOnline(displayID) != 0 { return }
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
            if CGDisplayIsOnline(displayID) != 0 { return }
        }
        throw DisplayError.failed("显示器暂未上线（系统可能仍在唤醒或锁屏中）")
    }

    private static func describe(_ id: CGDirectDisplayID) -> PhysicalDisplay {
        let builtin = CGDisplayIsBuiltin(id) != 0
        let mode = CGDisplayCopyDisplayMode(id)
        let w = mode?.pixelWidth ?? CGDisplayPixelsWide(id)
        let h = mode?.pixelHeight ?? CGDisplayPixelsHigh(id)
        return PhysicalDisplay(
            id: stableID(id),
            cgID: id,
            name: name(for: id, builtin: builtin),
            connection: builtin ? "内置" : "外接",
            width: w,
            height: h,
            refreshRate: mode?.refreshRate ?? 0,
            isBuiltin: builtin
        )
    }

    /// 显示器 UUID 在重新插拔后保持稳定，可区分两台相同型号的显示器。
    private static func stableID(_ id: CGDirectDisplayID) -> String {
        if let u = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
           let s = CFUUIDCreateString(nil, u) as String? {
            return s
        }
        return "\(CGDisplayVendorNumber(id))-\(CGDisplayModelNumber(id))-\(CGDisplaySerialNumber(id))"
    }

    private static func name(for id: CGDirectDisplayID, builtin: Bool) -> String {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        if let screen = NSScreen.screens.first(where: { ($0.deviceDescription[key] as? NSNumber)?.uint32Value == id }) {
            return screen.localizedName
        }
        return builtin ? "内建显示器" : "显示器 \(id)"
    }
}
