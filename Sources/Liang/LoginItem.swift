import AppKit
import ServiceManagement

/// Liang as a login item (System Settings › General › Login Items). Asked
/// about once, at first launch; from then on only the menu's switch turns it.
@MainActor
enum LoginItem {
    static var enabled: Bool { SMAppService.mainApp.status == .enabled }

    static func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            NSLog("Liang: login item \(on ? "register" : "unregister") failed: \(error.localizedDescription)")
        }
    }

    /// Asks at the first launch only, so the answer sticks.
    static func askOnFirstLaunch() {
        let key = "loginItem.offered"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        UserDefaults.standard.set(true, forKey: key)
        let alert = NSAlert()
        alert.messageText = "让 Liang 开机自动启动吗？"
        alert.informativeText = "Liang 常驻在菜单栏，开机启动就不用每次手动打开。以后可以在面板右上角的设置里随时改。"
        alert.addButton(withTitle: "开机启动")
        alert.addButton(withTitle: "暂不")
        NSApplication.shared.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { set(true) }
    }

    /// Re-registers when the app now runs from somewhere else, say after it
    /// was installed into /Applications, so login starts this copy.
    static func followMoves() {
        let key = "loginItem.path", path = Bundle.main.bundleURL.path
        defer { UserDefaults.standard.set(path, forKey: key) }
        guard enabled, UserDefaults.standard.string(forKey: key) != path else { return }
        try? SMAppService.mainApp.unregister()
        set(true)
    }
}
