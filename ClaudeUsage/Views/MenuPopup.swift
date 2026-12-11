import AppKit
import SwiftUI

/// The menu bar dropdown in a window of its own, opened by `claudeusage://open`.
/// Beside a notch macOS may not draw the menu bar item at all, and a MenuBarExtra can't be opened
/// from code, so this stands in for it: same content, under the menu bar, closed by clicking away.
struct MenuPopup: View {
    static let windowID = "popup"

    private static var window: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(windowID) == true }
    }

    var body: some View {
        MenuView()
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            // Behave like the dropdown: go away as soon as focus moves to another window or app.
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
                if let window = note.object as? NSWindow, window === Self.window { window.close() }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
                Self.window?.close()
            }
    }
}
