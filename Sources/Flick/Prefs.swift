import Foundation

/// Settings (SPEC §7), stored in UserDefaults.
enum Prefs {
    private static let d = UserDefaults.standard

    static func registerDefaults() {
        d.register(defaults: [
            "holdMilliseconds": 250,
            "emailMaxDimension": 2000,
            "emailJPEGQuality": 0.82,
            "emailTargetKB": 500,
            "hotkeyEnabled": true,
        ])
    }

    static var holdMilliseconds: Int { get { d.integer(forKey: "holdMilliseconds") } set { d.set(newValue, forKey: "holdMilliseconds") } }
    static var emailMaxDimension: Int { get { d.integer(forKey: "emailMaxDimension") } set { d.set(newValue, forKey: "emailMaxDimension") } }
    static var emailJPEGQuality: Double { get { d.double(forKey: "emailJPEGQuality") } set { d.set(newValue, forKey: "emailJPEGQuality") } }
    static var emailTargetKB: Int { get { d.integer(forKey: "emailTargetKB") } set { d.set(newValue, forKey: "emailTargetKB") } }
    static var hotkeyEnabled: Bool { get { d.bool(forKey: "hotkeyEnabled") } set { d.set(newValue, forKey: "hotkeyEnabled") } }
    static var lastActionID: String? { get { d.string(forKey: "lastActionID") } set { d.set(newValue, forKey: "lastActionID") } }
    static var onboarded: Bool { get { d.bool(forKey: "onboarded") } set { d.set(newValue, forKey: "onboarded") } }
}
