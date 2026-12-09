import Foundation

/// status.claude.com summary (Statuspage.io JSON API), decoded with `.convertFromSnakeCase`.
struct StatusPageSummary: Decodable {
    let status: Overall
    let components: [Component]
    let incidents: [Incident]
    let scheduledMaintenances: [Incident]

    struct Overall: Decodable {
        /// none, minor, major, critical, maintenance
        let indicator: String
        let description: String
    }

    struct Component: Decodable, Identifiable, Hashable {
        let id: String
        let name: String
        /// operational, degraded_performance, partial_outage, major_outage, under_maintenance
        let status: String
        let group: Bool?
        let position: Int?

        var humanStatus: String {
            switch status {
            case "operational": return "Operational"
            case "degraded_performance": return "Degraded"
            case "partial_outage": return "Partial outage"
            case "major_outage": return "Major outage"
            case "under_maintenance": return "Maintenance"
            default: return status.replacingOccurrences(of: "_", with: " ").capitalized
            }
        }
    }

    struct Incident: Decodable, Identifiable, Hashable {
        let id: String
        let name: String
        /// investigating, identified, monitoring, resolved; scheduled, in_progress, verifying, completed
        let status: String
        let impact: String?
        let shortlink: String?
        let createdAt: String?
        let updatedAt: String?
        let scheduledFor: String?
        let scheduledUntil: String?
        let incidentUpdates: [Update]?
        let components: [Component]?

        struct Update: Decodable, Hashable {
            let status: String
            let body: String
            let createdAt: String?
        }

        var latestUpdate: Update? { incidentUpdates?.first }
        var link: URL? { shortlink.flatMap(URL.init(string:)) }
    }

    /// The real services, without the "Visit www.status……" placeholder row and group headers.
    var services: [Component] {
        components
            .filter { $0.group != true && !$0.name.lowercased().hasPrefix("visit ") }
            .sorted { ($0.position ?? 0) < ($1.position ?? 0) }
    }

    /// Incidents Anthropic hasn't closed. "Monitoring" ones stay open after the fix is in.
    var openIncidents: [Incident] { incidents.filter { $0.status != "resolved" && $0.status != "postmortem" } }

    enum Health: Int, Comparable {
        case operational, maintenance, monitoring, degraded, major
        static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    /// One state from the page's indicator and its open incidents. The page often reports "none" while an
    /// incident is still open, so the incidents count too; the header, banner and menu bar all use this.
    var health: Health {
        var health: Health
        switch status.indicator {
        case "major", "critical": health = .major
        case "minor": health = .degraded
        case "maintenance": health = .maintenance
        default: health = .operational
        }
        if openIncidents.contains(where: { $0.status != "monitoring" }) { health = max(health, .degraded) }
        else if !openIncidents.isEmpty { health = max(health, .monitoring) }
        return health
    }

    var headline: String {
        switch health {
        case .operational: return "All Claude systems operational"
        case .maintenance: return status.description
        case .monitoring:
            return openIncidents.count == 1 ? "Recovering · Anthropic is monitoring a fix" : "Recovering · monitoring \(openIncidents.count) incidents"
        case .degraded, .major:
            if status.indicator != "none" { return status.description }
            return openIncidents.count == 1 ? "Incident under investigation" : "\(openIncidents.count) incidents under investigation"
        }
    }

    /// Value for `StatusDot`: yellow while monitoring, orange when degraded, red for a major outage.
    var dotState: String {
        switch health {
        case .operational: return "none"
        case .maintenance: return "maintenance"
        case .monitoring: return "minor"
        case .degraded: return "major"
        case .major: return "critical"
        }
    }

    /// Anything the banner warns about (not planned maintenance) also badges the menu bar mark.
    var isAlert: Bool { health >= .monitoring }
}
