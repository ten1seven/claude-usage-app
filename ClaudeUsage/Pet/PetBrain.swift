import Foundation
import Observation

/// What the desktop pet is up to. One at a time; the most urgent wins.
enum PetMood: String, CaseIterable {
    /// Nothing working: looks around and goes for short walks.
    case idle
    /// At least one session is working.
    case working
    /// A session is working with subagents: tiny radios pitch in.
    case helpers
    /// A session asked a question or wants a plan approved.
    case asking
    /// A session just finished.
    case celebrating
    /// The session or weekly limit is used up and nothing is running.
    case spent
    /// Nothing has worked for a while.
    case asleep

    var label: String {
        switch self {
        case .idle: return "Idle"
        case .working: return "Working"
        case .helpers: return "Working with helpers"
        case .asking: return "A session needs you"
        case .celebrating: return "Finished"
        case .spent: return "Limit reached"
        case .asleep: return "Asleep"
        }
    }
}

/// What the pet holds while it works.
enum PetTool: String { case quill, lens, gear }

/// The few facts about a session the pet reacts to.
struct PetSession: Equatable {
    var id: String
    var isBusy: Bool
    var helpers = 0
    var tool = PetTool.quill
    var needsAnswer = false
}

/// Turns session changes into moods. No drawing and no clocks of its own: callers pass the time in.
@MainActor
@Observable
final class PetBrain {
    static let sleepAfter: TimeInterval = 10 * 60
    /// Shorter turns than this end without a fuss.
    static let worthCelebrating: TimeInterval = 20
    static let longRun: TimeInterval = 5 * 60
    /// Calm moods stay at least this long, so quick changes don't flicker.
    static let minimumHold: TimeInterval = 1.5

    private(set) var mood = PetMood.idle
    private(set) var moodSince: Date
    private(set) var busyCount = 0
    private(set) var helperCount = 0
    private(set) var tool = PetTool.quill
    private(set) var bigCelebration = false
    /// The session a click should open: the one asking, or the one that just finished.
    private(set) var focusSession: String?
    /// Set from the pet's menu to try a mood; nil follows the sessions.
    var preview: PetMood?

    @ObservationIgnored private var sessions: [PetSession] = []
    @ObservationIgnored private var limitReached = false
    @ObservationIgnored private var busySince: [String: Date] = [:]
    @ObservationIgnored private var celebrateUntil: Date?
    @ObservationIgnored private var finishedSession: String?
    @ObservationIgnored private var lastActive: Date

    init(now: Date = Date()) {
        moodSince = now
        lastActive = now
    }

    var shownMood: PetMood { preview ?? mood }
    var shownHelpers: Int { preview == .helpers ? max(3, helperCount) : helperCount }

    func update(sessions new: [PetSession], limitReached: Bool, now: Date = Date()) {
        for session in new {
            if session.isBusy {
                if busySince[session.id] == nil { busySince[session.id] = now }
            } else if let started = busySince.removeValue(forKey: session.id) {
                let length = now.timeIntervalSince(started)
                if length >= Self.worthCelebrating {
                    bigCelebration = length >= Self.longRun
                    celebrateUntil = now.addingTimeInterval(bigCelebration ? 8 : 4)
                    finishedSession = session.id
                }
            }
        }
        // A session that quit mid-turn didn't finish: forget it quietly.
        let ids = Set(new.map(\.id))
        busySince = busySince.filter { ids.contains($0.key) }
        sessions = new
        self.limitReached = limitReached
        tick(now: now)
    }

    func tick(now: Date = Date()) {
        let busy = sessions.filter(\.isBusy)
        if !busy.isEmpty { lastActive = now }
        let helpers = busy.reduce(0) { $0 + $1.helpers }
        if busyCount != busy.count { busyCount = busy.count }
        if helperCount != helpers { helperCount = helpers }
        if let current = busy.first?.tool, current != tool { tool = current }

        let asking = busy.first(where: \.needsAnswer)
        let celebrating = celebrateUntil.map { now < $0 } ?? false
        let next: PetMood
        if asking != nil { next = .asking }
        else if celebrating { next = .celebrating }
        else if helpers > 0 { next = .helpers }
        else if !busy.isEmpty { next = .working }
        else if limitReached { next = .spent }
        else if now.timeIntervalSince(lastActive) >= Self.sleepAfter { next = .asleep }
        else { next = .idle }

        let focus = asking?.id ?? (celebrating ? finishedSession : nil)
        if focus != focusSession { focusSession = focus }
        guard next != mood else { return }
        let urgent = next == .asking || next == .celebrating
        guard urgent || now.timeIntervalSince(moodSince) >= Self.minimumHold else { return }
        mood = next
        moodSince = now
    }
}
