import SwiftUI

/// Claude Code sessions running on this Mac: which are working, which are idle, and their subagents.
struct SessionsSection: View {
    @Environment(AppModel.self) private var model
    @State private var showAll = false

    /// Working sessions always show; idle ones fill up to this many rows.
    private static let collapsedRows = 5

    var body: some View {
        let sessions = model.sessions
        let working = sessions.filter(\.isBusy).count
        let visible = showAll ? sessions : Array(sessions.prefix(max(working, Self.collapsedRows)))
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                CardLabel("Active sessions")
                Spacer()
                Text(summary(working: working, idle: sessions.count - working))
                    .font(.system(size: 10)).foregroundStyle(CardTheme.tertiary)
            }
            // Redraw the "working 3 min" labels between scans.
            TimelineView(.periodic(from: .now, by: 30)) { context in
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(visible.enumerated()), id: \.element.id) { index, session in
                        if index > 0 { CardHairline().padding(.vertical, 10) }
                        SessionRow(session: session, now: context.date)
                    }
                    if sessions.count > visible.count || showAll && sessions.count > Self.collapsedRows {
                        CardHairline().padding(.vertical, 10)
                        Button(showAll ? "Show fewer" : "\(sessions.count - visible.count) more idle") {
                            withAnimation(.easeOut(duration: 0.15)) { showAll.toggle() }
                        }
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(CardTheme.secondary)
                    }
                }
                .cardPanel(cornerRadius: 14, padding: 14)
            }
        }
    }

    private func summary(working: Int, idle: Int) -> String {
        switch (working, idle) {
        case (0, _): return "\(idle) idle"
        case (_, 0): return "\(working) working"
        default: return "\(working) working · \(idle) idle"
        }
    }
}

private struct SessionRow: View {
    var session: ActiveSession
    var now: Date
    @Environment(AppModel.self) private var model
    @State private var hovering = false

    var body: some View {
        content
            .onTapGesture { if let url = session.openURL { NSWorkspace.shared.open(url) } }
            .help(((session.openURL != nil ? ["Click to open in Claude"] : []) + tooltip).joined(separator: "\n"))
            .onHover { hovering = $0 }
            .contextMenu { actions }
    }

    /// The same actions in the right-click menu and the ⋯ button that shows on hover.
    @ViewBuilder private var actions: some View {
        if let url = session.openURL {
            Button("Open in Claude") { NSWorkspace.shared.open(url) }
        }
        if let url = session.importURL {
            Button("Continue a Copy in Claude") { NSWorkspace.shared.open(url) }
        }
        Button("Show Folder in Finder") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: session.cwd)])
        }
        .disabled(session.cwd.isEmpty)
        Button("Copy Session ID") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(session.id, forType: .string)
        }
        Divider()
        Button("End Session…", role: .destructive) { confirmEnd() }
    }

    private func confirmEnd() {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "End “\(session.name)”?"
        var detail: [String] = []
        if session.openURL != nil {
            detail.append("This quits the Claude Code process the Claude app runs for this session (PID \(session.pid)). The conversation is saved, but the Claude app may show the session as stopped or with an error. To stop it the usual way, open it in Claude instead.")
        } else {
            detail.append("This quits the Claude Code process (PID \(session.pid)) running in \(session.project.isEmpty ? "its folder" : session.project), as if you quit it yourself. The conversation is saved: pick it up again with claude --resume \(session.id).")
        }
        if session.isBusy {
            detail.append("It's working right now, so the step in progress (a command or file edit, for example) will be cut off.")
        }
        alert.informativeText = detail.joined(separator: "\n\n")
        let end = alert.addButton(withTitle: "End Session")
        end.hasDestructiveAction = true
        if session.openURL != nil { alert.addButton(withTitle: "Open in Claude") }
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        // Cancel, not End, is the default: Return shouldn't kill a session.
        end.keyEquivalent = ""
        NSApp.activate(ignoringOtherApps: true)
        let response = alert.runModal()
        if response == .alertFirstButtonReturn {
            let target = session
            Task { await model.endSession(target) }
        } else if response == .alertSecondButtonReturn, session.openURL != nil, let url = session.openURL {
            NSWorkspace.shared.open(url)
        }
    }

    private var content: some View {
        HStack(alignment: .top, spacing: 10) {
            ActivityDot(isBusy: session.isBusy)
                .padding(.top, 4)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(session.name)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundStyle(CardTheme.primary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    if hovering, session.openURL != nil {
                        Image(systemName: "arrow.up.forward")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(CardTheme.secondary)
                    }
                    Spacer(minLength: 8)
                    Text((session.isBusy ? "working" : "idle") + elapsed)
                        .font(.system(size: 11, weight: session.isBusy ? .medium : .regular))
                        .foregroundStyle(session.isBusy ? GaugeStyle.brand : CardTheme.tertiary)
                        .monospacedDigit()
                        .fixedSize()
                    if hovering {
                        Menu { actions } label: {
                            Image(systemName: "ellipsis.circle")
                                .font(.system(size: 13))
                                .foregroundStyle(CardTheme.secondary)
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .help("More")
                    }
                }
                HStack(alignment: .firstTextBaseline) {
                    Text(details)
                        .font(.system(size: 11))
                        .foregroundStyle(CardTheme.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    if let usage = session.usage, usage.requests > 0 {
                        Text(Formatting.currency(usage.cost, cents: usage.cost < 100))
                            .font(.system(size: 11))
                            .foregroundStyle(CardTheme.tertiary)
                            .monospacedDigit()
                            .fixedSize()
                            .help("Since this session started: \(Formatting.tokens(usage.fresh)) tokens over \(usage.requests.formatted()) requests, at API list prices")
                    }
                }
                if let line = activityLine {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: session.isBusy ? "play.fill" : "text.bubble")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(session.isBusy ? GaugeStyle.brand : CardTheme.tertiary)
                        Text(line)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(session.isBusy ? CardTheme.primary.opacity(0.85) : CardTheme.secondary)
                    .padding(.top, 1)
                }
                ForEach(session.subagents) { agent in
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.system(size: 9, weight: .semibold))
                        Text(agent.description.isEmpty ? agent.type : "\(agent.type) · \(agent.description)")
                            .lineLimit(1)
                            .truncationMode(.tail)
                        if let model = agent.model {
                            Text(Pricing.displayName(model)).foregroundStyle(CardTheme.tertiary).fixedSize()
                        }
                    }
                    .font(.system(size: 11))
                    .foregroundStyle(CardTheme.secondary)
                    .padding(.top, 2)
                }
            }
        }
        .contentShape(Rectangle())
        .padding(.horizontal, 6).padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(hovering ? 0.06 : 0)))
        .padding(.horizontal, -6).padding(.vertical, -4)
    }

    /// Working: the step it's on (or its plan step). Idle: what you last asked it.
    private var activityLine: String? {
        guard let activity = session.activity else { return nil }
        if session.isBusy {
            if let step = activity.step {
                return activity.parallelSteps > 1 ? "\(step) (+\(activity.parallelSteps - 1) more)" : step
            }
            if let plan = activity.planStep { return plan }
            return activity.prompt.map { "On: \($0)" }
        }
        return activity.prompt
    }

    private var tooltip: [String] {
        var lines: [String] = []
        if let activity = session.activity {
            if let prompt = activity.prompt { lines.append("You asked: \(prompt)") }
            if let plan = activity.planStep {
                lines.append(activity.planProgress.map { "Plan, step \($0.0) of \($0.1): \(plan)" } ?? "Plan: \(plan)")
            }
            if session.isBusy, let step = activity.step { lines.append("Now: \(step)") }
        }
        lines.append(session.cwd)
        return lines
    }

    private var details: String {
        var parts = [session.project, session.source]
        if let model = session.model { parts.append(Pricing.displayName(model)) }
        return parts.joined(separator: " · ")
    }

    private var elapsed: String {
        let seconds = now.timeIntervalSince(session.statusSince)
        return seconds < 60 ? "" : " " + Formatting.countdown(to: now, from: session.statusSince)
    }
}

/// Orange and breathing while the session works, a grey dot while it waits.
private struct ActivityDot: View {
    var isBusy: Bool

    var body: some View {
        PulsingDot(isBusy: isBusy)
            .frame(width: 8, height: 8)
            // Clicks belong to the row.
            .allowsHitTesting(false)
    }
}

/// The pulse runs in Core Animation: a repeating SwiftUI animation lays out the whole menu on every frame,
/// and the menu's window keeps doing that after it closes.
private struct PulsingDot: NSViewRepresentable {
    var isBusy: Bool

    func makeNSView(context: Context) -> DotView { DotView() }
    func updateNSView(_ view: DotView, context: Context) { view.isBusy = isBusy }

    final class DotView: NSView {
        var isBusy = false { didSet { if isBusy != oldValue { refresh() } } }
        private static let pulseKey = "pulse"

        init() {
            super.init(frame: .zero)
            let dot = CAShapeLayer()
            dot.path = CGPath(ellipseIn: CGRect(x: 0, y: 0, width: 8, height: 8), transform: nil)
            layer = dot
            wantsLayer = true
            refresh()
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            refresh()
        }

        private func refresh() {
            guard let dot = layer as? CAShapeLayer else { return }
            dot.fillColor = NSColor(isBusy ? GaugeStyle.brand : Color.white.opacity(0.25)).cgColor
            guard isBusy else { return dot.removeAnimation(forKey: Self.pulseKey) }
            guard dot.animation(forKey: Self.pulseKey) == nil else { return }
            let pulse = CABasicAnimation(keyPath: "opacity")
            pulse.fromValue = 1
            pulse.toValue = 0.35
            pulse.duration = 0.9
            pulse.autoreverses = true
            pulse.repeatCount = .infinity
            pulse.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            pulse.isRemovedOnCompletion = false
            dot.add(pulse, forKey: Self.pulseKey)
        }
    }
}
