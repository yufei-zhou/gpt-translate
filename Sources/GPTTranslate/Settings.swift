import Foundation
import Security

enum AppPaths {
    static let support: URL = {
        let url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("GPTTranslate", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()
}

@MainActor
final class AppSettings: ObservableObject {
    static let shared = AppSettings()
    private let defaults = UserDefaults.standard

    @Published var model: String { didSet { defaults.set(model, forKey: "model") } }
    @Published var alignment: Bool { didSet { defaults.set(alignment, forKey: "alignment") } }
    @Published var fontSize: Double { didSet { defaults.set(fontSize, forKey: "fontSize") } }

    private init() {
        defaults.register(defaults: [
            "model": Models.terra.id,
            "alignment": true,
            "fontSize": 15.0,
        ])
        // A model that is no longer offered (an earlier version of one that is) moves to the current one.
        let saved = defaults.string(forKey: "model") ?? Models.terra.id
        model = Models.translation.contains { $0.id == saved } ? saved : Models.current(for: saved)
        alignment = defaults.bool(forKey: "alignment")
        fontSize = defaults.double(forKey: "fontSize")
    }
}

/// The API key lives in the login keychain, never on disk in plain text.
@MainActor
enum Keychain {
    private static let service = "io.github.yufei-zhou.GPTTranslate"
    private static let account = "openai-api-key"
    private static var cached: String?

    /// Whether a key is saved, without reading (decrypting) it, so it never triggers a Keychain prompt.
    static var hasKey: Bool {
        if cached != nil { return true }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        return SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess
    }

    static var apiKey: String? {
        if let cached { return cached }
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data, let key = String(data: data, encoding: .utf8) else { return nil }
        cached = key
        return key
    }

    @discardableResult
    static func setAPIKey(_ key: String?) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        SecItemDelete(base as CFDictionary)
        cached = nil
        guard let key, !key.isEmpty else { return true }
        var add = base
        add[kSecValueData as String] = Data(key.utf8)
        add[kSecAttrLabel as String] = "GPT Translate API Key"
        let ok = SecItemAdd(add as CFDictionary, nil) == errSecSuccess
        if ok { cached = key }
        return ok
    }
}
