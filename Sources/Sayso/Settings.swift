import Foundation
import Security

/// Which company answers: decided by the key, never by a switch. A key starting with `sk-ant-` is Claude's.
enum Provider: String {
    case openai, anthropic

    static func detect(_ key: String) -> Provider { key.hasPrefix("sk-ant-") ? .anthropic : .openai }

    /// The provider of the key saved last (during tests, of `SAYSO_API_KEY`).
    static var current: Provider {
        if let test = ProcessInfo.processInfo.environment["SAYSO_API_KEY"], !test.isEmpty { return detect(test) }
        return Provider(rawValue: UserDefaults.standard.string(forKey: "provider") ?? "") ?? .openai
    }

    /// Used in error messages.
    var name: String { self == .openai ? "OpenAI" : "Claude" }
}

/// Keys live only in the Keychain (service "Sayso", account "openai" or "anthropic"). Each provider keeps its own,
/// so pasting the other company's key switches over and pasting the first one again switches back.
enum Keychain {
    private static let service = "Sayso"

    /// Read once per launch, so the Keychain is asked (and may prompt) only the first time.
    nonisolated(unsafe) private static var cached: [Provider: String] = [:]
    private static let lock = NSLock()

    static func readKey(_ provider: Provider = .current) -> String? {
        lock.lock()
        defer { lock.unlock() }
        if let key = cached[provider] { return key }
        guard let key = readFromKeychain(provider) else { return nil }
        cached[provider] = key
        // A key stored by another tool (e.g. the `security` command) belongs to that tool, so macOS asks again
        // whenever this app is rebuilt. Storing it once under the app's own name ends those prompts.
        let flag = provider == .openai ? "keychainOwnedByApp" : "keychainOwnedByApp.\(provider.rawValue)"
        if !UserDefaults.standard.bool(forKey: flag), store(key, provider) {
            UserDefaults.standard.set(true, forKey: flag)
        }
        return key
    }

    private static func readFromKeychain(_ provider: Provider) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let key = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !key.isEmpty else { return nil }
        return key
    }

    /// Checks for a stored key without reading it (no Keychain prompt).
    static func hasKey(_ provider: Provider = .current) -> Bool {
        if let test = ProcessInfo.processInfo.environment["SAYSO_API_KEY"] { return !test.isEmpty }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnAttributes as String: true,
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    /// Saves the key under its provider and makes that provider the one in use.
    @discardableResult
    static func saveKey(_ key: String) -> Bool {
        let clean = key.filter { !$0.isWhitespace }
        guard !clean.isEmpty else { return false }
        let provider = Provider.detect(clean)
        lock.lock()
        cached[provider] = nil
        lock.unlock()
        guard store(clean, provider) else { return false }
        UserDefaults.standard.set(provider.rawValue, forKey: "provider")
        return true
    }

    /// Replaces the stored key with one owned by this app.
    private static func store(_ clean: String, _ provider: Provider) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        var add = base
        add[kSecValueData as String] = Data(clean.utf8)
        for _ in 0..<3 where SecItemAdd(add as CFDictionary, nil) == errSecSuccess { return true }
        return false
    }
}

/// A model choice and how it is asked to reason (lower is faster here; quality was measured at these settings).
struct ModelOption: Identifiable, Hashable {
    let id: String
    let name: String
    let effort: String

    static let openai = [
        ModelOption(id: "gpt-6.2-sol", name: "Sol", effort: "low"),
        ModelOption(id: "gpt-6.1-terra", name: "Terra", effort: "low"),
        ModelOption(id: "gpt-6-luna", name: "Luna", effort: "none"),
    ]
    /// Sonnet 5.6 always thinks; `_claude.md` and medium effort keep its drafting out of the answer (at low it still
    /// leaked). Opus 5.6 leaked too without being better, and Haiku broke the format; see eval/README.md, rounds 8 and 9.
    static let anthropic = [
        ModelOption(id: "claude-sonnet-5-6", name: "Sonnet", effort: "medium"),
    ]

    static func options(for provider: Provider) -> [ModelOption] { provider == .openai ? openai : anthropic }
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()

    /// Follows the saved key; each provider remembers its own model choice.
    @Published private(set) var provider: Provider
    @Published var modelID: String {
        didSet { UserDefaults.standard.set(modelID, forKey: Self.modelKey(provider)) }
    }

    var model: ModelOption {
        let options = ModelOption.options(for: provider)
        return options.first { $0.id == modelID } ?? options[0]
    }

    private static func modelKey(_ provider: Provider) -> String { provider == .openai ? "model" : "model.\(provider.rawValue)" }
    private static func savedModel(_ provider: Provider) -> String {
        // A model that is no longer offered (replaced by a newer one) falls back to the first.
        let options = ModelOption.options(for: provider), saved = UserDefaults.standard.string(forKey: modelKey(provider))
        return options.first { $0.id == saved }?.id ?? options[0].id
    }

    /// Called after a key is saved: switches to that key's provider and its remembered model.
    func keyChanged() {
        let now = Provider.current
        guard now != provider else { return }
        provider = now
        modelID = Self.savedModel(now)
    }

    @Published var hotkey: Hotkey {
        didSet {
            if let data = try? JSONEncoder().encode(hotkey) { UserDefaults.standard.set(data, forKey: "hotkey") }
            onHotkeyChange?()
        }
    }
    var onHotkeyChange: (() -> Void)?
    /// Set while the shortcut recorder is listening.
    @Published var recordingHotkey = false {
        didSet { onHotkeyChange?() }
    }

    private init() {
        provider = Provider.current
        modelID = Self.savedModel(Provider.current)
        var saved = UserDefaults.standard.data(forKey: "hotkey").flatMap { try? JSONDecoder().decode(Hotkey.self, from: $0) } ?? .default
        // ⌘ ⌘ became the default in 1.0.1. Whoever still had the old default (never chose a shortcut) moves over, once.
        // (1.0.1 changed it only for that launch and forgot to save it, hence the new flag name.)
        if !UserDefaults.standard.bool(forKey: "hotkeyMovedToCommandTap") {
            UserDefaults.standard.set(true, forKey: "hotkeyMovedToCommandTap")
            if saved == .previousDefault {
                saved = .default
                if let data = try? JSONEncoder().encode(saved) { UserDefaults.standard.set(data, forKey: "hotkey") }
            }
        }
        hotkey = saved
    }
}
