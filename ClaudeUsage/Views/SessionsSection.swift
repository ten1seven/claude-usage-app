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

    var body: some View {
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
                    Spacer(minLength: 8)
                    Text((session.isBusy ? "working" : "idle") + elapsed)
                        .font(.system(size: 11, weight: session.isBusy ? .medium : .regular))
                        .foregroundStyle(session.isBusy ? GaugeStyle.brand : CardTheme.tertiary)
                        .monospacedDigit()
                        .fixedSize()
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
        .help(session.cwd)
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
    @State private var dim = false

    var body: some View {
        Circle()
            .fill(isBusy ? GaugeStyle.brand : Color.white.opacity(0.25))
            .frame(width: 8, height: 8)
            .opacity(isBusy && dim ? 0.35 : 1)
            .animation(isBusy ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default, value: dim)
            .onAppear { dim = isBusy }
            .onChange(of: isBusy) { _, busy in dim = busy }
    }
}
