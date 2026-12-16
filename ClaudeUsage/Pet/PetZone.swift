import AppKit
import Observation

/// The part of one display Ohm is allowed in. Stored against the display itself, so it survives the
/// arrangement changing and comes back when that display is plugged in again.
struct PetZone: Codable, Equatable {
    /// The display's UUID, which outlives reboots and replugging (display IDs don't).
    var display: String
    var displayName: String
    /// Measured from the display's bottom-left corner.
    var rect: CGRect
}

extension NSScreen {
    var petZoneID: String? {
        guard let number = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID,
              let uuid = CGDisplayCreateUUIDFromDisplayID(number)?.takeRetainedValue() else { return nil }
        return CFUUIDCreateString(nil, uuid) as String
    }

    /// The screen holding the point, or else the closest one, so a point in the gap between displays
    /// (or where a display used to be) still lands somewhere you can see.
    static func nearest(to point: NSPoint) -> NSScreen? {
        screens.first { $0.frame.contains(point) } ?? screens.min { distance(from: point, to: $0.frame) < distance(from: point, to: $1.frame) }
    }

    private static func distance(from point: NSPoint, to rect: CGRect) -> CGFloat {
        hypot(max(rect.minX - point.x, 0, point.x - rect.maxX), max(rect.minY - point.y, 0, point.y - rect.maxY))
    }
}

/// Holds Ohm's zone and says where it is right now.
@MainActor
@Observable
final class PetZoneStore {
    static let shared = PetZoneStore()
    /// The smallest zone Ohm fits in with a little room to pace.
    static let minimum = CGSize(width: Ohm.size.width + 60, height: Ohm.size.height)
    private static let key = "petZone"

    private(set) var zone: PetZone?
    /// Bumped when displays come and go, so anything reading `active` looks again.
    private var arrangement = 0
    @ObservationIgnored var onChange: () -> Void = {}

    private init() {
        if let data = UserDefaults.standard.data(forKey: Self.key) {
            zone = try? JSONDecoder().decode(PetZone.self, from: data)
        }
    }

    /// The zone in screen coordinates, trimmed to what's visible on its display now (menu bar, Dock,
    /// a lower resolution). Nil with no zone, or while its display is unplugged: Ohm then roams as usual.
    var active: CGRect? {
        _ = arrangement
        guard let zone, let screen = NSScreen.screens.first(where: { $0.petZoneID == zone.display }) else { return nil }
        return Self.fit(zone.rect.offsetBy(dx: screen.frame.minX, dy: screen.frame.minY), into: screen.visibleFrame)
    }

    /// For Settings.
    var summary: String {
        guard let zone else { return "Ohm roams the display you put it on." }
        guard active != nil else { return "\(zone.displayName) isn't connected, so Ohm is roaming freely until it's back." }
        return "Ohm stays in its zone on \(zone.displayName)."
    }

    /// `rect` is in screen coordinates.
    func set(_ rect: CGRect, on screen: NSScreen) {
        guard let id = screen.petZoneID else { return }
        let fitted = Self.fit(rect, into: screen.visibleFrame)
        zone = PetZone(display: id, displayName: screen.localizedName,
                       rect: fitted.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY))
        save()
    }

    func clear() {
        guard zone != nil else { return }
        zone = nil
        save()
    }

    func screensChanged() { arrangement += 1 }

    private func save() {
        if let zone, let data = try? JSONEncoder().encode(zone) {
            UserDefaults.standard.set(data, forKey: Self.key)
        } else {
            UserDefaults.standard.removeObject(forKey: Self.key)
        }
        onChange()
    }

    /// Moves and, only if it must, shrinks the rectangle so all of it is inside `bounds` and Ohm fits.
    static func fit(_ rect: CGRect, into bounds: CGRect) -> CGRect {
        let width = min(max(rect.width, minimum.width), bounds.width)
        let height = min(max(rect.height, minimum.height), bounds.height)
        return CGRect(x: min(max(rect.minX, bounds.minX), bounds.maxX - width),
                      y: min(max(rect.minY, bounds.minY), bounds.maxY - height), width: width, height: height)
    }
}

// MARK: Drawing a zone

/// Dims every display and lets you drag out a rectangle on one of them.
@MainActor
final class PetZoneEditor {
    static let shared = PetZoneEditor()
    private var windows: [NSWindow] = []
    private var observer: NSObjectProtocol?

    func begin() {
        guard windows.isEmpty else { return }
        let current = PetZoneStore.shared.active
        for screen in NSScreen.screens {
            let window = ZoneWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = false
            window.level = .statusBar
            window.isReleasedWhenClosed = false
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
            let view = ZoneView(screen: screen, current: current)
            view.onFinish = { [weak self] rect in
                if let rect { PetZoneStore.shared.set(rect, on: screen) }
                self?.end()
            }
            window.contentView = view
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            windows.append(window)
        }
        NSApp.activate(ignoringOtherApps: true)
        let mouse = NSEvent.mouseLocation
        (windows.first { $0.frame.contains(mouse) } ?? windows.first)?.makeKeyAndOrderFront(nil)
        // The overlays were sized for this arrangement; if it changes mid-drag, start over rather than guess.
        observer = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                          object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    private func end() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        let closing = windows
        windows = []
        closing.forEach { $0.close() }
    }
}

private final class ZoneWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override func cancelOperation(_ sender: Any?) { (contentView as? ZoneView)?.onFinish(nil) }
}

private final class ZoneView: NSView {
    /// A rectangle in screen coordinates, or nil for "never mind".
    var onFinish: (CGRect?) -> Void = { _ in }
    private let screenFrame: CGRect
    private let allowed: CGRect
    private let current: CGRect?
    private var start: NSPoint?
    private var selection: CGRect?

    init(screen: NSScreen, current: CGRect?) {
        screenFrame = screen.frame
        // In this view's coordinates, which start at the display's bottom-left corner.
        allowed = screen.visibleFrame.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY)
        self.current = current.flatMap { $0.intersects(screen.frame) ? $0.offsetBy(dx: -screen.frame.minX, dy: -screen.frame.minY) : nil }
        super.init(frame: NSRect(origin: .zero, size: screen.frame.size))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .crosshair) }

    override func mouseDown(with event: NSEvent) {
        start = clamp(convert(event.locationInWindow, from: nil))
        selection = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        let point = clamp(convert(event.locationInWindow, from: nil))
        selection = CGRect(x: min(start.x, point.x), y: min(start.y, point.y), width: abs(point.x - start.x), height: abs(point.y - start.y))
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { start = nil }
        // A stray click isn't a zone.
        guard let selection, selection.width > 8 || selection.height > 8 else {
            self.selection = nil
            needsDisplay = true
            return
        }
        onFinish(PetZoneStore.fit(selection, into: allowed).offsetBy(dx: screenFrame.minX, dy: screenFrame.minY))
    }

    override func rightMouseDown(with event: NSEvent) { onFinish(nil) }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 { onFinish(nil) } else { super.keyDown(with: event) }
    }

    private func clamp(_ point: NSPoint) -> NSPoint {
        NSPoint(x: min(max(point.x, allowed.minX), allowed.maxX), y: min(max(point.y, allowed.minY), allowed.maxY))
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.35).setFill()
        bounds.fill()
        let shown = selection.map { $0.width > 8 || $0.height > 8 ? PetZoneStore.fit($0, into: allowed) : $0 }
        if let current, shown == nil { outline(current, dashed: true) }
        if let shown { outline(shown, dashed: false) }

        let text = NSAttributedString(string: "Drag a box around the area Ohm can roam.  Esc to cancel.", attributes: [
            .font: NSFont.systemFont(ofSize: 15, weight: .medium), .foregroundColor: NSColor.white,
        ])
        let size = text.size()
        let pill = CGRect(x: allowed.midX - size.width / 2 - 16, y: allowed.maxY - size.height - 44, width: size.width + 32, height: size.height + 16)
        NSColor.black.withAlphaComponent(0.7).setFill()
        NSBezierPath(roundedRect: pill, xRadius: pill.height / 2, yRadius: pill.height / 2).fill()
        text.draw(at: NSPoint(x: pill.minX + 16, y: pill.minY + 8))
    }

    private func outline(_ rect: CGRect, dashed: Bool) {
        // Punch the zone out of the dimming so you see exactly what it covers.
        NSColor.clear.setFill()
        rect.fill(using: .copy)
        NSColor.controlAccentColor.withAlphaComponent(dashed ? 0.08 : 0.16).setFill()
        rect.fill(using: .sourceOver)
        let path = NSBezierPath(rect: rect.insetBy(dx: 1, dy: 1))
        path.lineWidth = 2
        if dashed { path.setLineDash([8, 6], count: 2, phase: 0) }
        NSColor.controlAccentColor.setStroke()
        path.stroke()
    }
}
