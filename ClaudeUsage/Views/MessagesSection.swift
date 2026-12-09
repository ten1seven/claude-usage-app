import SwiftUI

struct MessagesSection: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        let messages = model.messages
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                CardLabel("Messages")
                Spacer()
                if !messages.isEmpty {
                    Text("\(messages.count)").font(.system(size: 11)).foregroundStyle(CardTheme.tertiary)
                }
            }
            if messages.isEmpty {
                HStack(spacing: 8) {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                    Text("No incidents, sign-in problems, or limits close to running out.")
                        .font(.system(size: 12))
                        .foregroundStyle(CardTheme.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardPanel(cornerRadius: 12, padding: 12)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(messages.enumerated()), id: \.element.id) { index, message in
                        if index > 0 { CardHairline().padding(.vertical, 10) }
                        MessageRow(message: message)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .cardPanel(cornerRadius: 16, padding: 14)
            }
        }
    }
}

struct MessageRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openURL) private var openURL
    let message: StatusMessage

    private var tint: Color {
        switch message.kind {
        case .incident: return .orange
        case .maintenance: return .blue
        case .auth, .signIn: return CardTheme.warning
        case .limit: return CardTheme.danger
        case .pace: return CardTheme.warning
        case .error: return CardTheme.secondary
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: message.kind.symbol)
                .foregroundStyle(tint)
                .frame(width: 16)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(alignment: .firstTextBaseline) {
                    Text(message.title).font(.system(size: 13, weight: .medium)).lineLimit(2)
                    Spacer()
                    if let date = message.date {
                        Text(Formatting.relativeString(date)).font(.system(size: 10)).foregroundStyle(CardTheme.tertiary)
                    }
                }
                if let detail = message.detail {
                    Text(.init(detail))
                        .font(.system(size: 11))
                        .foregroundStyle(CardTheme.secondary)
                        .lineLimit(4)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if message.action == .renew {
                    Button(model.isRenewing ? "Renewing…" : "Renew Now") { Task { await model.renewNow() } }
                        .disabled(model.isRenewing)
                        .controlSize(.small)
                        .padding(.top, 4)
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if case .open(let url) = message.action { openURL(url) } }
        .help({ if case .open(let url) = message.action { return url.absoluteString } else { return "" } }())
    }
}
