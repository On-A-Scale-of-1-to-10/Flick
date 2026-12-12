import AppKit

/// Checks GitHub Releases for a newer version and offers the download page. Never installs anything (SPEC §1).
enum Updater {
    static let repo = "On-A-Scale-of-1-to-10/Flick"

    /// `quiet`: say nothing when up to date or offline (the daily background check).
    static func check(quiet: Bool) {
        if quiet, let last = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date, Date().timeIntervalSince(last) < 86_400 { return }
        var request = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases/latest")!)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        URLSession.shared.dataTask(with: request) { data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            DispatchQueue.main.async {
                UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
                guard let tag = json?["tag_name"] as? String, let page = (json?["html_url"] as? String).flatMap(URL.init) else {
                    if !quiet { alert("Couldn't check for updates", "No release found on GitHub, or you're offline.") }
                    return
                }
                let current = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
                if isNewer(tag, than: current) {
                    let a = NSAlert()
                    a.messageText = "Flick \(tag.trimmingCharacters(in: CharacterSet(charactersIn: "v"))) is available"
                    a.informativeText = "You have \(current). Download the new version from GitHub and replace the app in Applications."
                    a.addButton(withTitle: "Open Download Page")
                    a.addButton(withTitle: "Later")
                    NSApp.activate(ignoringOtherApps: true)
                    if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(page) }
                } else if !quiet {
                    alert("Flick is up to date", "Version \(current) is the latest.")
                }
            }
        }.resume()
    }

    private static func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }

    /// "v1.10.0" vs "1.9.2", numerically per component.
    static func isNewer(_ tag: String, than current: String) -> Bool {
        let parse = { (s: String) in s.trimmingCharacters(in: CharacterSet(charactersIn: "vV")).split(separator: ".").map { Int($0) ?? 0 } }
        let a = parse(tag), b = parse(current)
        for i in 0..<max(a.count, b.count) {
            let x = i < a.count ? a[i] : 0, y = i < b.count ? b[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    static func selfTest() {
        precondition(isNewer("v1.10.0", than: "1.9.2"))
        precondition(!isNewer("v0.1.0", than: "0.1.0"))
        precondition(!isNewer("0.1", than: "0.1.1"))
        print("Updater self-test passed")
    }
}
