import Foundation
import IOKit.pwr_mgt
import XDisplayCore

/// 防休眠：创建 PreventUserIdleSystemSleep 电源断言。
///
/// 注意：该断言阻止的是「空闲睡眠」。合盖睡眠由硬件触发，只有在已接入外接显示器与电源的「合盖模式」下才不会睡眠。
final class IOKitPowerBackend: PowerBackend {
    private var assertionID: IOPMAssertionID = 0

    func acquire(reason: String) throws {
        guard assertionID == 0 else { return }
        let result = IOPMAssertionCreateWithName(
            kIOPMAssertPreventUserIdleSystemSleep as CFString,
            IOPMAssertionLevel(kIOPMAssertionLevelOn),
            reason as CFString,
            &assertionID
        )
        guard result == kIOReturnSuccess else {
            assertionID = 0
            throw DisplayError.failed("IOPMAssertionCreate 失败（\(result)）")
        }
    }

    func release() {
        guard assertionID != 0 else { return }
        IOPMAssertionRelease(assertionID)
        assertionID = 0
    }

    deinit { release() }
}

/// 触发 macOS 原生锁屏。优先使用 login.framework 的私有函数 `SACLockScreenImmediate`，
/// 不可用时回退到 `pmset displaysleepnow`（需系统设置为「睡眠后立即要求密码」才会锁定）。
final class SystemLockBackendImpl: SystemLockBackend {
    private typealias LockFn = @convention(c) () -> Int32

    func lockSession() throws {
        if let handle = dlopen("/System/Library/PrivateFrameworks/login.framework/login", RTLD_NOW),
           let sym = dlsym(handle, "SACLockScreenImmediate") {
            let fn = unsafeBitCast(sym, to: LockFn.self)
            if fn() == 0 { return }
        }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/pmset")
        p.arguments = ["displaysleepnow"]
        do {
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw DisplayError.failed("pmset 退出码 \(p.terminationStatus)") }
        } catch {
            throw DisplayError.failed("无法锁屏：\(error.localizedDescription)")
        }
    }
}
