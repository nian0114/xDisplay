import AppKit
import CoreGraphics
import XDisplayCore

/// 基于 CoreGraphics 的物理显示器枚举与信号开关。
///
/// 断开信号使用私有函数 `CGSConfigureDisplayEnabled`（运行时通过 dlsym 查找），
/// 配置只在当前登录会话内生效（`.forSession`），重启或重新登录后系统会恢复显示器。
final class CGDisplayBackend: DisplayBackend {
    /// 由 xDisplay 自己创建的虚拟屏 ID，枚举物理屏时需排除。
    var excludedDisplayIDs: () -> Set<UInt32> = { [] }

    private typealias ConfigureEnabledFn = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError

    private static let configureEnabled: ConfigureEnabledFn? = {
        guard let h = dlopen(nil, RTLD_NOW), let sym = dlsym(h, "CGSConfigureDisplayEnabled") else { return nil }
        return unsafeBitCast(sym, to: ConfigureEnabledFn.self)
    }()

    func enumerate() -> [PhysicalDisplay] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }
        let excluded = excludedDisplayIDs()
        return ids.prefix(Int(count)).filter { !excluded.contains($0) }.map(Self.describe)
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
        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success else {
            throw DisplayError.failed("无法开始显示配置事务")
        }
        let err = fn(config, display.cgID, enabled)
        guard err == .success else {
            CGCancelDisplayConfiguration(config)
            throw DisplayError.failed("系统拒绝\(enabled ? "恢复" : "断开")该显示器（错误码 \(err.rawValue)）")
        }
        guard CGCompleteDisplayConfiguration(config, .forSession) == .success else {
            throw DisplayError.failed("应用显示配置失败")
        }
    }

    // MARK: -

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
