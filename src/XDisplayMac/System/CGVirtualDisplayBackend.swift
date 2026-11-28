import CoreGraphics
import Foundation
import XDisplayCore

/// 使用私有 `CGVirtualDisplay` 创建虚拟显示器。对象的生命周期即虚拟屏的生命周期：释放后屏幕消失。
final class CGVirtualDisplayBackend: VirtualDisplayBackend {
    private var displays: [String: CGVirtualDisplay] = [:]

    var activeDisplayIDs: Set<UInt32> { Set(displays.values.map(\.displayID)) }

    func mount(_ config: VirtualDisplayConfig) throws {
        guard displays[config.id] == nil else { return }
        guard NSClassFromString("CGVirtualDisplay") != nil else {
            throw DisplayError.unsupported("系统未提供虚拟显示器接口")
        }
        let desc = CGVirtualDisplayDescriptor()
        desc.name = config.name
        let scale = config.hidpi ? 2 : 1
        desc.maxPixelsWide = UInt32(config.width * scale)
        desc.maxPixelsHigh = UInt32(config.height * scale)
        // 按 110 PPI 估算物理尺寸，系统据此决定默认缩放。
        desc.sizeInMillimeters = CGSize(width: Double(config.width) / 110 * 25.4, height: Double(config.height) / 110 * 25.4)
        desc.vendorID = 0x7878   // "xx"
        desc.productID = 0x0001
        desc.serialNum = UInt32(truncatingIfNeeded: abs(config.id.hashValue))
        desc.queue = DispatchQueue.main

        guard let display = CGVirtualDisplay(descriptor: desc) else {
            throw DisplayError.failed("系统拒绝创建虚拟显示器")
        }
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = config.hidpi ? 1 : 0
        settings.modes = [CGVirtualDisplayMode(width: UInt32(config.width), height: UInt32(config.height),
                                               refreshRate: Double(config.hz))]
        guard display.apply(settings) else {
            throw DisplayError.failed("无法应用虚拟显示器分辨率 \(config.resolutionText)")
        }
        displays[config.id] = display
    }

    func unmount(id: String) {
        displays[id] = nil
    }
}
