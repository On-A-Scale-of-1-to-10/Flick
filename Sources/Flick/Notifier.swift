import AppKit
import UserNotifications

/// "Done" and failure notifications (SPEC §4). Clicking a success reveals the files; clicking a failure opens its log.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()

    func setUp() {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func post(title: String, body: String, reveal: [URL] = [], log: URL? = nil) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.userInfo = ["reveal": reveal.map(\.path), "log": log?.path ?? ""]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    /// Writes a failed job's commands and tool output to ~/Library/Logs/Flick.
    static func saveLog(_ text: String, name: String) -> URL? {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Flick")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "-")
        let safe = name.replacingOccurrences(of: "/", with: "-")
        let url = dir.appendingPathComponent("\(stamp) \(safe).log")
        return (try? text.write(to: url, atomically: true, encoding: .utf8)) != nil ? url : nil
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler completion: @escaping (UNNotificationPresentationOptions) -> Void) {
        completion([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler completion: @escaping () -> Void) {
        let info = response.notification.request.content.userInfo
        let reveal = (info["reveal"] as? [String] ?? []).map { URL(fileURLWithPath: $0) }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
        if !reveal.isEmpty {
            NSWorkspace.shared.activateFileViewerSelecting(reveal)
        } else if let log = info["log"] as? String, !log.isEmpty {
            NSWorkspace.shared.open(URL(fileURLWithPath: log))
        }
        completion()
    }
}
