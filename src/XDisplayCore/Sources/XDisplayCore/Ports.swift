import Foundation
import XDisplayProtocol

// 系统能力端口。Core 只依赖这些协议，具体实现在 macOS 应用层，测试中使用假实现。

public protocol DisplayBackend: AnyObject {
    /// 返回当前处于活动状态的物理显示器（不含虚拟屏）。
    func enumerate() -> [PhysicalDisplay]
    /// 启用或断开某个显示器的信号输出。
    func setEnabled(_ display: PhysicalDisplay, _ enabled: Bool) throws
}

public protocol VirtualDisplayBackend: AnyObject {
    func mount(_ config: VirtualDisplayConfig) throws
    func unmount(id: String)
}

public protocol PowerBackend: AnyObject {
    /// 创建阻止系统空闲睡眠的电源断言。
    func acquire(reason: String) throws
    func release()
}

public protocol SystemLockBackend: AnyObject {
    /// 触发 macOS 原生锁屏。
    func lockSession() throws
}

/// 应用锁遮罩（全屏防窥）。UI 相关，必须在主线程使用。
@MainActor
public protocol AppLockPresenter: AnyObject {
    func show()
    func hide()
}

public struct PersistedState: Codable, Equatable, Sendable {
    public var settings: AppSettings
    public var scenes: [SceneDefinition]
    public var virtuals: [VirtualDisplayConfig]
    public var awakeMode: AwakeMode
    public var proximity: ProximitySettings
    public var devices: [PairedDevice]
    public var macID: String
    /// 场景存储格式。1：内置场景以代码为准（早期版本）；2：保存的场景列表就是全部，内置场景也可被编辑、删除。
    public var scenesVersion: Int

    public static let currentScenesVersion = 2

    public init(settings: AppSettings, scenes: [SceneDefinition], virtuals: [VirtualDisplayConfig], awakeMode: AwakeMode,
                proximity: ProximitySettings = ProximitySettings(), devices: [PairedDevice] = [], macID: String = "",
                scenesVersion: Int = PersistedState.currentScenesVersion) {
        self.settings = settings
        self.scenes = scenes
        self.virtuals = virtuals
        self.awakeMode = awakeMode
        self.proximity = proximity
        self.devices = devices
        self.macID = macID
        self.scenesVersion = scenesVersion
    }

    // 兼容第一阶段写下的状态文件：新增字段缺失时使用默认值。
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        settings = try c.decode(AppSettings.self, forKey: .settings)
        scenes = try c.decode([SceneDefinition].self, forKey: .scenes)
        virtuals = try c.decode([VirtualDisplayConfig].self, forKey: .virtuals)
        awakeMode = try c.decode(AwakeMode.self, forKey: .awakeMode)
        proximity = try c.decodeIfPresent(ProximitySettings.self, forKey: .proximity) ?? ProximitySettings()
        devices = try c.decodeIfPresent([PairedDevice].self, forKey: .devices) ?? []
        macID = try c.decodeIfPresent(String.self, forKey: .macID) ?? ""
        scenesVersion = try c.decodeIfPresent(Int.self, forKey: .scenesVersion) ?? 1
    }
}

public protocol StateStore: AnyObject {
    func load() -> PersistedState?
    func save(_ state: PersistedState)
}

public protocol Cancellable: AnyObject {
    func cancel()
}

/// 定时器抽象，便于在测试中手动推进时间。
public protocol Scheduler: AnyObject {
    @discardableResult func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Cancellable
    @discardableResult func every(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Cancellable
}

public final class TimerScheduler: Scheduler {
    private final class Token: Cancellable {
        var timer: Timer?
        func cancel() { timer?.invalidate(); timer = nil }
    }

    public init() {}

    @discardableResult
    public func after(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Cancellable {
        make(seconds, repeats: false, action)
    }

    @discardableResult
    public func every(_ seconds: TimeInterval, _ action: @escaping @MainActor () -> Void) -> Cancellable {
        make(seconds, repeats: true, action)
    }

    private func make(_ seconds: TimeInterval, repeats: Bool, _ action: @escaping @MainActor () -> Void) -> Cancellable {
        let token = Token()
        let t = Timer(timeInterval: seconds, repeats: repeats) { _ in
            MainActor.assumeIsolated { action() }
        }
        RunLoop.main.add(t, forMode: .common)
        token.timer = t
        return token
    }
}

public final class JSONFileStore: StateStore {
    private let url: URL

    public init(url: URL) { self.url = url }

    public func load() -> PersistedState? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(PersistedState.self, from: data)
    }

    public func save(_ state: PersistedState) {
        do {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            try enc.encode(state).write(to: url, options: .atomic)
        } catch {
            NSLog("xDisplay: 保存状态失败 \(error)")
        }
    }
}
