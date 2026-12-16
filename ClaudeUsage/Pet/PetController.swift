import AppKit
import CoreServices
import Observation
import SwiftUI

/// What the window is doing to Ohm, as opposed to what the sessions are.
@MainActor
@Observable
final class PetMotion {
    var walking: CGFloat = 0
    var poked = Date.distantPast
    var reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    var saving = ProcessInfo.processInfo.isLowPowerModeEnabled
}

/// Never takes focus from the app you're in.
private final class PetPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// Handles the mouse itself: drag to move, click to poke, right-click for the menu.
private final class PetHostingView: NSHostingView<OhmView> {
    var onClick: () -> Void = {}
    var onDragStart: () -> Void = {}
    var onDragEnd: () -> Void = {}
    var makeMenu: () -> NSMenu? = { nil }
    private var grab: (mouse: NSPoint, origin: NSPoint)?
    private var dragged = false

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { self }

    override func mouseDown(with event: NSEvent) {
        guard let window else { return }
        grab = (NSEvent.mouseLocation, window.frame.origin)
        dragged = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let grab, let window else { return }
        let mouse = NSEvent.mouseLocation
        let delta = CGSize(width: mouse.x - grab.mouse.x, height: mouse.y - grab.mouse.y)
        if !dragged {
            guard hypot(delta.width, delta.height) > 3 else { return }
            dragged = true
            onDragStart()
        }
        window.setFrameOrigin(NSPoint(x: grab.origin.x + delta.width, y: grab.origin.y + delta.height))
    }

    override func mouseUp(with event: NSEvent) {
        guard grab != nil else { return }
        grab = nil
        if dragged { onDragEnd() } else { onClick() }
    }

    override func menu(for event: NSEvent) -> NSMenu? { makeMenu() }
    override func rightMouseDown(with event: NSEvent) {
        if let menu = makeMenu() { NSMenu.popUpContextMenu(menu, with: event, for: self) }
    }
}

/// Puts Ohm on the desktop and keeps it in step with the model.
@MainActor
final class PetController: NSObject {
    static let shared = PetController()

    let brain = PetBrain()
    private let motion = PetMotion()
    private weak var model: AppModel?
    private var panel: PetPanel?
    private var ticker: Timer?
    private var walk: Timer?
    private var monitors: [Any] = []
    private var watcher: FolderWatcher?
    private var dragging = false
    /// Where you put it: walks wander around this and come back.
    private var home = NSPoint.zero
    private var nextWalk = Date().addingTimeInterval(8)
    private var hiddenUntil: Date?
    private static let homeKey = "petHome"

    func setVisible(_ visible: Bool, model: AppModel) {
        self.model = model
        visible ? show() : hide()
    }

    private func show() {
        guard panel == nil else { return }
        let panel = PetPanel(contentRect: NSRect(origin: .zero, size: Ohm.size), styleMask: [.borderless, .nonactivatingPanel],
                             backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.ignoresMouseEvents = true
        // On every desktop, but not over full-screen apps (that would need .fullScreenAuxiliary).
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        let view = PetHostingView(rootView: OhmView(brain: brain, motion: motion))
        view.sizingOptions = []
        view.onClick = { [weak self] in self?.click() }
        view.onDragStart = { [weak self] in self?.dragging = true; self?.stopWalk() }
        view.onDragEnd = { [weak self] in self?.dropped() }
        view.makeMenu = { [weak self] in self?.menu() }
        panel.contentView = view
        self.panel = panel

        home = onScreen(savedHome())
        panel.setFrameOrigin(home)
        panel.orderFrontRegardless()
        PetZoneStore.shared.onChange = { [weak self] in self?.zoneChanged() }

        // Clicks outside the body go to whatever is underneath.
        let moved: (NSEvent) -> Void = { [weak self] _ in MainActor.assumeIsolated { self?.trackMouse() } }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .mouseMoved, handler: moved) { monitors.append(global) }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .mouseMoved, handler: { moved($0); return $0 }) { monitors.append(local) }

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(screensChanged), name: NSApplication.didChangeScreenParametersNotification, object: nil)
        center.addObserver(self, selector: #selector(powerChanged), name: .NSProcessInfoPowerStateDidChange, object: nil)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(powerChanged),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)

        // Session files change the moment a session starts or stops; the model's own poll is every 10 seconds.
        watcher = FolderWatcher(SessionScanner.directories) { [weak self] in
            Task { @MainActor in
                await self?.model?.scanSessions()
                self?.sync()
            }
        }
        ticker = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        sync()
    }

    private func hide() {
        stopWalk()
        ticker?.invalidate()
        ticker = nil
        watcher = nil
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        PetZoneStore.shared.onChange = {}
        panel?.close()
        panel = nil
        hiddenUntil = nil
        brain.preview = nil
    }

    // MARK: Following the model

    private func sync() {
        guard let model else { return }
        let sessions = model.sessions.map { session in
            let step = session.activity?.step ?? ""
            return PetSession(id: session.id, isBusy: session.isBusy, helpers: session.subagents.count,
                              tool: Self.tool(for: step), needsAnswer: step.hasPrefix("Waiting for you"))
        }
        let spent = [model.session, model.weekly].contains { limit in
            guard let limit, limit.fraction >= 1 else { return false }
            // Between a reset and the next refresh the old reading still says 100%.
            return limit.resetsAt.map { $0 > Date() } ?? true
        }
        brain.update(sessions: sessions, limitReached: spent)
    }

    private static func tool(for step: String) -> PetTool {
        if step.isEmpty || step.hasPrefix("Editing") || step.hasPrefix("Writing") { return .quill }
        if step.hasPrefix("Reading") || step.hasPrefix("Searching") { return .lens }
        return .gear
    }

    private func tick() {
        sync()
        if let until = hiddenUntil, until <= Date() {
            hiddenUntil = nil
            panel?.orderFrontRegardless()
        }
        guard hiddenUntil == nil, !motion.reduced, !motion.saving, !dragging, walk == nil,
              brain.shownMood == .idle, Date() >= nextWalk else { return }
        startWalk()
    }

    // MARK: Moving

    private func startWalk() {
        guard let panel else { return }
        let start = panel.frame.origin.x
        // Walks never leave the area home is in: its zone, or else its display. Only a drag changes displays.
        guard let area = area(for: home) else { return }
        // Without a zone Ohm paces around the spot you chose; inside one it has the run of the place.
        let wish = PetZoneStore.shared.active == nil ? home.x + .random(in: -160...160) : start + .random(in: -400...400)
        let target = clamp(NSPoint(x: wish, y: home.y), to: area).x
        nextWalk = Date().addingTimeInterval(.random(in: 15...45))
        guard abs(target - start) > 25 else { return }
        motion.walking = target > start ? 1 : -1
        walk = Timer.scheduledTimer(withTimeInterval: 1.0 / 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, let panel = self.panel else { return }
                var origin = panel.frame.origin
                let left = target - origin.x
                guard abs(left) > 1.2, self.brain.shownMood == .idle else { return self.stopWalk() }
                origin.x += left > 0 ? 1.1 : -1.1
                panel.setFrameOrigin(origin)
            }
        }
    }

    private func stopWalk() {
        walk?.invalidate()
        walk = nil
        if motion.walking != 0 { motion.walking = 0 }
    }

    private func dropped() {
        dragging = false
        guard let panel else { return }
        home = onScreen(panel.frame.origin)
        panel.setFrameOrigin(home)
        UserDefaults.standard.set(NSStringFromPoint(home), forKey: Self.homeKey)
        nextWalk = Date().addingTimeInterval(20)
    }

    private func savedHome() -> NSPoint {
        if let saved = UserDefaults.standard.string(forKey: Self.homeKey) { return NSPointFromString(saved) }
        guard let visible = NSScreen.main?.visibleFrame else { return .zero }
        return NSPoint(x: visible.maxX - Ohm.size.width - 40, y: visible.minY)
    }

    /// The ground line sits a little above the window's bottom edge.
    private static let below = Ohm.size.height - Ohm.ground - 4

    /// Where a window at `origin` is allowed to be: the zone if there is one, or else the visible part of
    /// the display it's on (the nearest one, if it's in the gap between displays or on one that's gone).
    private func area(for origin: NSPoint) -> CGRect? {
        if let zone = PetZoneStore.shared.active { return zone }
        let middle = NSPoint(x: origin.x + Ohm.size.width / 2, y: origin.y + Ohm.size.height / 2)
        return (NSScreen.nearest(to: middle) ?? NSScreen.main)?.visibleFrame
    }

    /// Keeps the whole window inside the area, with its feet on or above the bottom edge.
    private func clamp(_ origin: NSPoint, to area: CGRect) -> NSPoint {
        NSPoint(x: min(max(origin.x, area.minX), area.maxX - Ohm.size.width),
                y: min(max(origin.y, area.minY - Self.below), area.maxY - Ohm.size.height))
    }

    private func onScreen(_ origin: NSPoint) -> NSPoint {
        area(for: origin).map { clamp(origin, to: $0) } ?? origin
    }

    /// A new zone pulls Ohm inside if it isn't already; clearing one leaves Ohm where it stands.
    private func zoneChanged() {
        guard let panel else { return }
        stopWalk()
        home = onScreen(panel.frame.origin)
        panel.setFrameOrigin(home)
        UserDefaults.standard.set(NSStringFromPoint(home), forKey: Self.homeKey)
        nextWalk = Date().addingTimeInterval(8)
    }

    private func trackMouse() {
        guard let panel, !dragging else { return }
        let mouse = NSEvent.mouseLocation
        let point = NSPoint(x: mouse.x - panel.frame.minX, y: panel.frame.maxY - mouse.y)
        let outside = !Ohm.body.contains(point)
        if panel.ignoresMouseEvents != outside { panel.ignoresMouseEvents = outside }
    }

    @objc private func screensChanged() {
        guard let panel else { return }
        stopWalk()
        PetZoneStore.shared.screensChanged()
        // Start from the spot you chose, not wherever the last change pushed it, so Ohm goes back
        // when its display returns.
        home = onScreen(savedHome())
        panel.setFrameOrigin(home)
    }

    @objc private func powerChanged() {
        Task { @MainActor in
            motion.reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            motion.saving = ProcessInfo.processInfo.isLowPowerModeEnabled
            if motion.reduced || motion.saving { stopWalk() }
        }
    }

    // MARK: Clicks and menu

    private func click() {
        motion.poked = Date()
        guard let id = brain.focusSession, let url = model?.sessions.first(where: { $0.id == id })?.openURL else { return }
        NSWorkspace.shared.open(url)
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        let title = NSMenuItem(title: "Ohm: \(brain.shownMood.label)", action: nil, keyEquivalent: "")
        menu.addItem(title)
        for session in model?.sessions.filter(\.isBusy) ?? [] {
            let item = NSMenuItem(title: "Open \(session.project)", action: #selector(openSession(_:)), keyEquivalent: "")
            item.representedObject = session.openURL
            item.target = session.openURL == nil ? nil : self
            if session.openURL == nil { item.action = nil }
            menu.addItem(item)
        }
        menu.addItem(.separator())
        let previews = NSMenu()
        for mood in [nil] + PetMood.allCases.map(Optional.some) {
            let item = NSMenuItem(title: mood?.label ?? "Follow My Sessions", action: #selector(setPreview(_:)), keyEquivalent: "")
            item.representedObject = mood?.rawValue
            item.target = self
            item.state = brain.preview == mood ? .on : .off
            previews.addItem(item)
        }
        let preview = NSMenuItem(title: "Preview", action: nil, keyEquivalent: "")
        preview.submenu = previews
        menu.addItem(preview)
        menu.addItem(.separator())
        let hasZone = PetZoneStore.shared.zone != nil
        let zone = NSMenuItem(title: hasZone ? "Change Zone…" : "Set a Zone…", action: #selector(setZone), keyEquivalent: "")
        zone.target = self
        menu.addItem(zone)
        if hasZone {
            let free = NSMenuItem(title: "Clear Zone", action: #selector(clearZone), keyEquivalent: "")
            free.target = self
            menu.addItem(free)
        }
        menu.addItem(.separator())
        let nap = NSMenuItem(title: "Hide for an Hour", action: #selector(hideForAnHour), keyEquivalent: "")
        nap.target = self
        menu.addItem(nap)
        let off = NSMenuItem(title: "Turn Off Ohm", action: #selector(turnOff), keyEquivalent: "")
        off.target = self
        menu.addItem(off)
        return menu
    }

    @objc private func openSession(_ item: NSMenuItem) {
        if let url = item.representedObject as? URL { NSWorkspace.shared.open(url) }
    }

    @objc private func setPreview(_ item: NSMenuItem) {
        brain.preview = (item.representedObject as? String).flatMap(PetMood.init(rawValue:))
    }

    @objc private func setZone() { PetZoneEditor.shared.begin() }
    @objc private func clearZone() { PetZoneStore.shared.clear() }

    @objc private func hideForAnHour() {
        stopWalk()
        hiddenUntil = Date().addingTimeInterval(3_600)
        panel?.orderOut(nil)
    }

    @objc private func turnOff() {
        // `--pet` runs nothing else, so there's no setting to change and nothing left to keep open.
        if model?.scansSessionsOnly == true { NSApp.terminate(nil) } else { model?.showPet = false }
    }
}

/// Calls back, at most a few times a second, when anything in the folders changes.
private final class FolderWatcher {
    private var stream: FSEventStreamRef?
    private let onChange: () -> Void

    init(_ folders: [URL], onChange: @escaping () -> Void) {
        self.onChange = onChange
        guard !folders.isEmpty else { return }
        var context = FSEventStreamContext()
        context.info = Unmanaged.passUnretained(self).toOpaque()
        let callback: FSEventStreamCallback = { _, info, _, _, _, _ in
            guard let info else { return }
            Unmanaged<FolderWatcher>.fromOpaque(info).takeUnretainedValue().onChange()
        }
        stream = FSEventStreamCreate(nil, callback, &context, folders.map(\.path) as CFArray,
                                     FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.4,
                                     FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents))
        guard let stream else { return }
        FSEventStreamSetDispatchQueue(stream, .main)
        FSEventStreamStart(stream)
    }

    deinit {
        guard let stream else { return }
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}
