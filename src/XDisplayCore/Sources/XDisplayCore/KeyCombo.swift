import Foundation

/// 全局快捷键组合。`keyCode` 为 macOS 虚拟键码（kVK_*），`modifiers` 为自定义位掩码（与平台无关，便于持久化）。
public struct KeyCombo: Codable, Equatable, Hashable, Sendable {
    public struct Modifiers: OptionSet, Codable, Hashable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let control = Modifiers(rawValue: 1 << 0)
        public static let option = Modifiers(rawValue: 1 << 1)
        public static let shift = Modifiers(rawValue: 1 << 2)
        public static let command = Modifiers(rawValue: 1 << 3)
    }

    public var keyCode: Int
    public var modifiers: Modifiers

    public init(keyCode: Int, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// 应用锁应急解除键默认值：⌥ + Esc。
    public static let emergencyUnlock = KeyCombo(keyCode: 53, modifiers: [.option])
    public static let awayDefault = KeyCombo(keyCode: 0, modifiers: [.option, .shift])    // ⌥⇧A
    public static let backDefault = KeyCombo(keyCode: 11, modifiers: [.option, .shift])   // ⌥⇧B

    /// 至少包含 ⌃⌥⌘ 之一才允许作为全局快捷键，避免劫持普通输入。
    public var isValidGlobalShortcut: Bool {
        !modifiers.intersection([.control, .option, .command]).isEmpty
    }

    /// 仅用 ⌥ 或 ⌥⇧ 作修饰键的全局快捷键。macOS 15 起系统曾对这类组合限制过投递（沙盒应用最明显，之后有过调整，
    /// 各版本表现不一），注册可能成功但按下后没有反应。建议加上 ⌃ 或 ⌘。
    public var mayBeBlockedBySystem: Bool {
        !modifiers.isEmpty && modifiers.isSubset(of: [.option, .shift]) && modifiers.contains(.option)
    }

    /// 例如「⌥⇧A」。
    public var display: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + (Self.keyNames[keyCode] ?? "#\(keyCode)")
    }

    // 基于 ANSI 键盘布局的键码到字符映射（仅用于显示）。
    static let keyNames: [Int: String] = [
        0: "A", 1: "S", 2: "D", 3: "F", 4: "H", 5: "G", 6: "Z", 7: "X", 8: "C", 9: "V",
        11: "B", 12: "Q", 13: "W", 14: "E", 15: "R", 16: "Y", 17: "T", 18: "1", 19: "2",
        20: "3", 21: "4", 22: "6", 23: "5", 24: "=", 25: "9", 26: "7", 27: "-", 28: "8",
        29: "0", 30: "]", 31: "O", 32: "U", 33: "[", 34: "I", 35: "P", 37: "L", 38: "J",
        39: "'", 40: "K", 41: ";", 42: "\\", 43: ",", 44: "/", 45: "N", 46: "M", 47: ".",
        36: "↩", 48: "⇥", 49: "Space", 51: "⌫", 53: "Esc",
        122: "F1", 120: "F2", 99: "F3", 118: "F4", 96: "F5", 97: "F6", 98: "F7",
        100: "F8", 101: "F9", 109: "F10", 103: "F11", 111: "F12",
        123: "←", 124: "→", 125: "↓", 126: "↑",
    ]
}
