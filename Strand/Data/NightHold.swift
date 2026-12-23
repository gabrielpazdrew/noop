// Fork-only (phone-hub). Foundation-only: compiled into the app AND the NOOPiOSHubTests bundle.
//
// Holds today's sleep score and recovery until the wearer is clearly up. A night is scored as soon as a
// wake is seen, but a second sleep joins that night only once it is itself 60 minutes long
// (`SleepStager.minSleepMin`), so until then the scores would rest on the first part of the night.
// The rule is pure; the small amount of state it needs between passes is `NightHoldState`.
import Foundation

struct NightHoldRule {
    /// A second sleep shorter than this never becomes a session, so this is the earliest a score can settle.
    var minCoverageSec = 60 * 60
    /// How many different minutes since the wake must hold a reading. Without it, a link that dropped during sleep
    /// makes the end of the data look like the wake, and the first live minutes after it pass for a full hour.
    var minCoverageMinutes = 30
    /// The stretch at the end of the heart-rate data that decides "up" or "back asleep".
    var windowSec = 10 * 60
    /// The window's mean must be strictly more than this above the night's resting HR to count as up. Resting HR
    /// is a low point of the night, so ordinary sleep sits a little above it and being up sits well above.
    var upMarginBpm = 15.0
    /// Release by the clock whatever the data says: band off, no sync, or heart rate too thin to judge.
    var capSec = 150 * 60
    /// The window must hold heart rate in at least this many of its minutes, or it is too thin to judge.
    var minWindowMinutes = 5

    static let standard = NightHoldRule()
    /// Readings outside this are sensor noise or an off-wrist zero, never evidence.
    static let plausibleBpm = 30...220
}

struct NightHoldSample: Equatable {
    let ts: Int
    let bpm: Int
}

struct NightHoldBlock: Equatable {
    let start: Int
    let end: Int
    var edited = false
}

enum NightHoldDecision: Equatable {
    /// Nothing to hold: no main night ends today, or it was edited by hand.
    case none
    case held(lastWake: Int)
    case released(lastWake: Int)

    var isHeld: Bool { if case .held = self { return true }; return false }
}

enum NightHold {
    /// The end of the last session in the main-night group, or nil when there is no group or a session in it
    /// was edited by hand. `group` is the app's own night grouping, passed in so there is no second copy of it.
    static func lastWake(_ blocks: [NightHoldBlock], group: ([NightHoldBlock]) -> [Int]?) -> Int? {
        guard !blocks.isEmpty, let night = group(blocks)?.map({ blocks[$0] }), !night.isEmpty,
              !night.contains(where: \.edited) else { return nil }
        return night.map(\.end).max()
    }

    /// `releasedWake` is the wake the last release was for. A later sleep has to start after that release and
    /// last an hour, so it always moves the wake by more than `minCoverageSec`; a smaller move is the detector
    /// refining the same wake, and a shown score is not pulled back for that.
    static func decide(lastWake: Int?, restingHr: Int?, samples: [NightHoldSample], now: Int,
                       releasedWake: Int? = nil, rule: NightHoldRule = .standard) -> NightHoldDecision {
        guard let wake = lastWake else { return .none }
        if now - wake >= rule.capSec { return .released(lastWake: wake) }
        // A release later than now was stamped by a wrong clock; it must not switch the hold off until then.
        if let released = releasedWake, released <= now, wake <= released + rule.minCoverageSec { return .released(lastWake: wake) }

        let usable = samples.filter { $0.ts > wake && $0.ts <= now && NightHoldRule.plausibleBpm.contains($0.bpm) }
        guard let newest = usable.map(\.ts).max(), newest - wake >= rule.minCoverageSec,
              let resting = restingHr else { return .held(lastWake: wake) }
        guard Set(usable.map { ($0.ts - wake) / 60 }).count >= rule.minCoverageMinutes else {
            return .held(lastWake: wake)
        }
        let window = usable.filter { $0.ts > newest - rule.windowSec }
        guard Set(window.map { (newest - $0.ts) / 60 }).count >= rule.minWindowMinutes else {
            return .held(lastWake: wake)
        }
        let mean = Double(window.reduce(0) { $0 + $1.bpm }) / Double(window.count)
        return mean > Double(resting) + rule.upMarginBpm ? .released(lastWake: wake) : .held(lastWake: wake)
    }

    // MARK: words

    static let waitingTitle = "Settling"
    static let waitingDetail = "Scores show about an hour after you're up."
}

/// What has to survive between scoring passes, and a relaunch: which day is held, and the last release.
struct NightHoldState {
    static let shared = NightHoldState(defaults: .standard)
    let defaults: UserDefaults

    private static let dayKey = "noop.nightHold.day"
    private static let wakeKey = "noop.nightHold.lastWake"
    private static let releasedKey = "noop.nightHold.releasedWake"

    /// The wake the current hold is for, nil when nothing is held.
    var heldWake: Int? { defaults.string(forKey: Self.dayKey) == nil ? nil : int(Self.wakeKey) }
    var releasedWake: Int? { int(Self.releasedKey) }

    func isHeld(day: String) -> Bool { defaults.string(forKey: Self.dayKey) == day }

    /// Record what a pass decided, once its rows are saved.
    func record(_ decision: NightHoldDecision, day: String, now: Int = Int(Date().timeIntervalSince1970),
                rule: NightHoldRule = .standard) {
        if case .held(let wake) = decision {
            defaults.set(day, forKey: Self.dayKey)
            defaults.set(wake, forKey: Self.wakeKey)
            return
        }
        defaults.removeObject(forKey: Self.dayKey)
        defaults.removeObject(forKey: Self.wakeKey)
        if case .released(let wake) = decision,
           releasedWake.map({ $0 > now || wake > $0 + rule.minCoverageSec }) ?? true {
            defaults.set(wake, forKey: Self.releasedKey)
        }
    }

    /// True once the cap has passed on a night still held. Every other release needs new heart rate, which moves
    /// the scoring fingerprint by itself; this is the one release that is due with no new data, so the
    /// "nothing changed" gates must let it through.
    func capIsDue(now: Int, rule: NightHoldRule = .standard) -> Bool {
        heldWake.map { now - $0 >= rule.capSec } ?? false
    }

    /// False when the held wake moved to less than an hour ago while the watcher slept: overnight, every sync moves
    /// it, and a pass can only hold again. True once released, so the watcher's last look refreshes the other surfaces.
    func isWorthChecking(now: Int, rule: NightHoldRule = .standard) -> Bool {
        heldWake.map { now - $0 >= rule.minCoverageSec } ?? true
    }

    /// When to look again while held: an hour after the wake, then every `retrySec`, and at the cap.
    func nextCheck(now: Int, retrySec: Int = 10 * 60, rule: NightHoldRule = .standard) -> Int? {
        guard let wake = heldWake else { return nil }
        let cap = wake + rule.capSec
        if now >= cap { return now + retrySec }
        return min(max(wake + rule.minCoverageSec, now + retrySec), cap)
    }

    private func int(_ key: String) -> Int? { defaults.object(forKey: key) as? Int }
}
