import AppKit
import ClipCore
import SwiftUI

@main
struct ClipSourceApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    /// Off when another app (Clausium) shows the history: ClipSource keeps recording without an icon.
    @AppStorage(MenuBarIcon.key) private var showIcon = true

    var body: some Scene {
        MenuBarExtra(isInserted: $showIcon) {
            // Close the menu window after a copy, like the ⌥⌘V panel.
            HistoryView(onPicked: { NSApp.keyWindow?.orderOut(nil) })
                .environmentObject(AppModel.shared)
        } label: {
            MenuBarLabel(model: AppModel.shared)
        }
        .menuBarExtraStyle(.window)

        Settings {
            SettingsView()
                .environmentObject(AppModel.shared)
        }
    }
}

/// Menu bar: the icon only. A new copy shows its source next to the icon for a few seconds
/// (Settings → "Show new copy in the menu bar for").
struct MenuBarLabel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        HStack(spacing: 4) {
            icon
            if let text = model.menuBarFlash {
                Text(text)
                    .transition(.move(edge: .leading).combined(with: .opacity))
            }
        }
    }

    @ViewBuilder private var icon: some View {
        if model.paused {
            Image(systemName: "pause.circle")
        } else if model.menuBarFlash != nil {
            Image(systemName: "checkmark.circle.fill")
        } else {
            Image(nsImage: BrandIcons.menuBar)
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var hotKey: HotKey?
    private var panel: HistoryPanel?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        MainActor.assumeIsolated {
            let model = AppModel.shared
            model.start()
            if PanelSnapshot.runIfRequested(model: model) { return }
            model.pasteSwitcher = PasteSwitcher(model: model)
            model.onPasteSwitcherSettingChanged = { MainActor.assumeIsolated { AppModel.shared.updatePasteSwitcher() } }
            model.updatePasteSwitcher()
            model.selectionCopier = SelectionCopier(model: model)
            model.updateSelectionCopier()
            // Accessibility may be granted later; check again periodically until both features are running.
            Timer.scheduledTimer(withTimeInterval: 5, repeats: true) { timer in
                MainActor.assumeIsolated {
                    let model = AppModel.shared
                    model.updatePasteSwitcher()
                    model.updateSelectionCopier()
                    let switcherDone = model.pasteSwitcher?.isRunning == true || !model.holdToChoosePaste
                    let copierDone = model.selectionCopier?.isRunning == true || !model.copyOnSelect
                    if switcherDone && copierDone { timer.invalidate() }
                }
            }
            panel = HistoryPanel(model: model)
            // ⌥⌘V opens the history panel.
            hotKey = HotKey(keyCode: HotKey.keyV, modifiers: HotKey.optionCommand) { [weak self] in
                self?.panel?.toggle()
            }
        }
    }

    /// Opening the app again while its icon is hidden opens the history panel.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        MainActor.assumeIsolated { if !MenuBarIcon.isShown { panel?.show() } }
        return true
    }

    /// Widget taps: `clipsource://panel` opens the panel, `clipsource://restore/<id>` re-copies an entry.
    func application(_ application: NSApplication, open urls: [URL]) {
        MainActor.assumeIsolated {
            for url in urls where url.scheme == WidgetBridge.urlScheme {
                switch url.host {
                case "restore":
                    if let id = Int64(url.lastPathComponent) { AppModel.shared.restore(id: id) }
                case "auth-callback":
                    break  // handled by the sign-in session
                case "menubar":
                    MenuBarIcon.apply(url)  // clipsource://menubar?show=0|1
                case "set":
                    RemoteSettings.apply(url)  // clipsource://set?copyOnSelect=1 (from Clausium's settings)
                case "settings":
                    NSApp.activate(ignoringOtherApps: true)
                    NSApp.sendAction(Selector(("showSettingsWindow:")), to: nil, from: nil)
                default:
                    panel?.show()
                }
            }
        }
    }
}


/// Whether ClipSource shows its menu bar icon. Hidden, it keeps recording (⌥⌘V, hold ⌘V, copy toast and
/// sync still work) and another app such as Clausium shows recent copies; reopening the app opens the panel.
enum MenuBarIcon {
    static let key = "showMenuBarIcon"

    static var isShown: Bool { UserDefaults.standard.object(forKey: key) as? Bool ?? true }

    static func set(_ shown: Bool) { UserDefaults.standard.set(shown, forKey: key) }

    /// `clipsource://menubar?show=0|1`
    static func apply(_ url: URL) {
        let value = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "show" }?.value
        set(value != "0")
    }
}


/// Settings another app (Clausium) may change: `clipsource://set?key=value`. Only these keys, each checked
/// and set through the model so its side effects run (paste switcher, selection copier, widget).
@MainActor
enum RemoteSettings {
    static func apply(_ url: URL) {
        let model = AppModel.shared
        for item in URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? [] {
            guard let value = item.value else { continue }
            let flag = value == "1" || value == "true"
            switch item.name {
            case "showCopyHUD": model.showCopyHUD = flag
            case "holdToChoosePaste": model.holdToChoosePaste = flag
            case "copyOnSelect": model.copyOnSelect = flag
            case "widgetHidesContent": model.widgetHidesContent = flag
            case "paused": model.paused = flag
            case "menuBarFlashSeconds": if let n = Int(value), (0...15).contains(n) { model.menuBarFlashSeconds = n }
            case "retentionDays": if let n = Int(value), (1...3650).contains(n) { model.retentionDays = n }
            case "switcherCount": if let n = Int(value), (5...200).contains(n) { model.switcherCount = n }
            case "maxEntries": if let n = Int(value), (100...100_000).contains(n) { model.maxEntries = n }
            default: break
            }
        }
    }
}
