import AppKit
import Foundation
import Observation
import Sparkle

/// Sparkle auto-updates. Checks daily against the appcast on the project's GitHub Pages site
/// (SUFeedURL in Info.plist) and installs only updates signed with the project's EdDSA key.
@MainActor
@Observable
final class Updater {
    private(set) var canCheckForUpdates = false
    /// A version the daily check found that hasn't been looked at yet. The app lives in the menu bar, so
    /// Sparkle's window could open unseen behind other apps; the menu shows a banner instead.
    var availableVersion: String?
    @ObservationIgnored private let controller: SPUStandardUpdaterController?
    @ObservationIgnored private let reminders = GentleReminders()
    @ObservationIgnored private var observation: NSKeyValueObservation?

    /// `enabled: false` for snapshot renders. Debug builds run from DerivedData and never update either.
    init(enabled: Bool = true) {
        guard enabled, Bundle.main.object(forInfoDictionaryKey: "SUFeedURL") != nil,
              !Bundle.main.bundlePath.contains("/DerivedData/") else {
            controller = nil
            return
        }
        let controller = SPUStandardUpdaterController(startingUpdater: true, updaterDelegate: nil, userDriverDelegate: reminders)
        self.controller = controller
        reminders.onChange = { [weak self] version in self?.availableVersion = version }
        observation = controller.updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            let can = updater.canCheckForUpdates
            Task { @MainActor in self?.canCheckForUpdates = can }
        }
    }

    var isAvailable: Bool { controller != nil }

    var automaticallyChecks: Bool {
        get { controller?.updater.automaticallyChecksForUpdates ?? false }
        set { controller?.updater.automaticallyChecksForUpdates = newValue }
    }

    static var currentVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "?"
        let build = info?["CFBundleVersion"] as? String ?? "?"
        return "\(version) (\(build))"
    }

    func checkForUpdates() {
        NSApp.activate(ignoringOtherApps: true)
        controller?.checkForUpdates(nil)
    }
}

/// Sparkle's "gentle reminders" for background apps: when a scheduled check finds an update and the app
/// isn't in front, Sparkle leaves showing it to us and the menu shows a banner.
private final class GentleReminders: NSObject, SPUStandardUserDriverDelegate {
    var onChange: ((String?) -> Void)?

    var supportsGentleScheduledUpdateReminders: Bool { true }

    func standardUserDriverShouldHandleShowingScheduledUpdate(_ update: SUAppcastItem, andInImmediateFocus immediateFocus: Bool) -> Bool {
        // Let Sparkle show its window only if the app is already in front (Settings is open, say).
        immediateFocus
    }

    func standardUserDriverWillHandleShowingUpdate(_ handleShowingUpdate: Bool, forUpdate update: SUAppcastItem, state: SPUUserUpdateState) {
        if !state.userInitiated { onChange?(update.displayVersionString) }
    }

    func standardUserDriverDidReceiveUserAttention(forUpdate update: SUAppcastItem) { onChange?(nil) }

    func standardUserDriverWillFinishUpdateSession() { onChange?(nil) }
}
