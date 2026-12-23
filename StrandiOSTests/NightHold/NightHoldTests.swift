// Fork-only (phone-hub): tests for the hold on today's sleep score and recovery. Synthetic values only.
import XCTest

final class NightHoldTests: XCTestCase {
    /// A synthetic wake. Every other time is minutes from it.
    let wake = 1_700_000_000
    let resting = 50
    var suiteName = ""
    var state: NightHoldState!

    override func setUp() {
        super.setUp()
        suiteName = "nighthold.tests.\(UUID().uuidString)"
        state = NightHoldState(defaults: UserDefaults(suiteName: suiteName)!)
    }

    override func tearDown() {
        state.defaults.removePersistentDomain(forName: suiteName)
        super.tearDown()
    }

    func at(_ minutes: Int) -> Int { wake + minutes * 60 }

    /// One sample every `every` seconds over (from, to] minutes after the wake.
    func hr(_ from: Int, _ to: Int, bpm: Int, every: Int = 10) -> [NightHoldSample] {
        stride(from: at(from) + every, through: at(to), by: every).map { NightHoldSample(ts: $0, bpm: bpm) }
    }

    func held(_ samples: [NightHoldSample], now: Int, resting: Int? = 50, released: Int? = nil) -> Bool {
        NightHold.decide(lastWake: wake, restingHr: resting, samples: samples, now: now,
                         releasedWake: released).isHeld
    }

    // MARK: the rule table

    func testNoMainNightIsNoHold() {
        XCTAssertEqual(NightHold.decide(lastWake: nil, restingHr: 50, samples: [], now: at(5)), .none)
    }

    func testHeldUntilAnHourOfHeartRateThenReleased() {
        XCTAssertTrue(held(hr(0, 59, bpm: 80), now: at(59)))
        XCTAssertFalse(held(hr(0, 60, bpm: 80), now: at(60)))
        XCTAssertFalse(held(hr(0, 61, bpm: 80), now: at(61)))
    }

    /// Coverage counts, not the clock: an unsynced hour is still held.
    func testClockPastAnHourWithoutTheDataStaysHeld() {
        XCTAssertTrue(held(hr(0, 59, bpm: 80), now: at(100)))
    }

    func testMarginIsStrictlyMoreThanFifteen() {
        XCTAssertTrue(held(hr(0, 60, bpm: 64), now: at(60)))
        XCTAssertTrue(held(hr(0, 60, bpm: 65), now: at(60)))
        XCTAssertFalse(held(hr(0, 60, bpm: 66), now: at(60)))
    }

    /// Only the last ten minutes decide: up and about earlier does not release once asleep again.
    func testOnlyTheLastTenMinutesCount() {
        XCTAssertTrue(held(hr(0, 50, bpm: 95) + hr(50, 60, bpm: 52), now: at(60)))
        XCTAssertFalse(held(hr(0, 50, bpm: 52) + hr(50, 60, bpm: 95), now: at(60)))
    }

    func testCapReleasesByTheClockWhateverTheDataSays() {
        let asleep = hr(0, 149, bpm: 52)
        XCTAssertTrue(held(asleep, now: at(149)))
        XCTAssertTrue(held(asleep, now: at(150) - 1))
        XCTAssertFalse(held(asleep, now: at(150)))
    }

    func testMissingRestingHeartRateHoldsUntilTheCap() {
        XCTAssertTrue(held(hr(0, 120, bpm: 90), now: at(120), resting: nil))
        XCTAssertFalse(held(hr(0, 150, bpm: 90), now: at(150), resting: nil))
    }

    func testNoHeartRateHoldsUntilTheCap() {
        XCTAssertTrue(held([], now: at(149)))
        XCTAssertFalse(held([], now: at(150)))
    }

    func testSparseHeartRateHolds() {
        // Four readings in four of the last ten minutes: too thin. A fifth minute is enough.
        let four = hr(0, 50, bpm: 80) + [NightHoldSample(ts: at(53), bpm: 90), NightHoldSample(ts: at(55), bpm: 90),
                    NightHoldSample(ts: at(58), bpm: 90), NightHoldSample(ts: at(60), bpm: 90)]
        XCTAssertTrue(held(four, now: at(60)))
        XCTAssertFalse(held(four + [NightHoldSample(ts: at(56), bpm: 90)], now: at(60)))
    }

    /// The link dropped during sleep, so the data ends early and that end looks like the wake. Live heart rate from
    /// minute 71 is no evidence about the missing hour: a few minutes of it must not release the night.
    func testAGapAfterTheWakeIsNotAnHourOfHeartRate() {
        let live = hr(71, 149, bpm: 80)
        XCTAssertTrue(held(live, now: at(77)))
        XCTAssertTrue(held(live, now: at(99)))
        XCTAssertFalse(held(live, now: at(100)))
    }

    /// An overnight sync lands in pieces, so every piece looks like a night that has just ended.
    func testHistoryArrivingInChunksIsHeldUntilTheRealWake() {
        for chunkEnd in stride(from: -360, through: 0, by: 45) {
            let samples = hr(-480, chunkEnd, bpm: 53)
            for now in [chunkEnd + 1, chunkEnd + 44] {
                let d = NightHold.decide(lastWake: at(chunkEnd), restingHr: resting, samples: samples, now: at(now),
                                         releasedWake: state.releasedWake)
                XCTAssertTrue(d.isHeld, "chunk \(chunkEnd)")
                state.record(d, day: "d", now: at(now))
            }
        }
        XCTAssertTrue(held(hr(0, 59, bpm: 80), now: at(59), released: state.releasedWake))
        XCTAssertFalse(held(hr(0, 60, bpm: 80), now: at(60), released: state.releasedWake))
    }

    func testImplausibleAndFutureReadingsAreIgnored() {
        XCTAssertTrue(held(hr(0, 50, bpm: 80) + hr(50, 60, bpm: 0), now: at(60)))
        XCTAssertTrue(held(hr(0, 60, bpm: 52) + hr(50, 60, bpm: 250, every: 30), now: at(60)))
        XCTAssertTrue(held(hr(0, 70, bpm: 80), now: at(55)))
    }

    // MARK: the last wake

    func testLastWakeIsTheEndOfTheGroupNotOfALaterNap() {
        let blocks = [NightHoldBlock(start: at(-480), end: at(-60)), NightHoldBlock(start: at(-30), end: wake),
                      NightHoldBlock(start: at(360), end: at(430))]
        XCTAssertEqual(NightHold.lastWake(blocks) { _ in [0, 1] }, wake)
    }

    func testHandEditedNightIsNotHeldButAnEditedNapDoesNotMatter() {
        let night = NightHoldBlock(start: at(-480), end: wake)
        let nap = NightHoldBlock(start: at(360), end: at(430), edited: true)
        var edited = night
        edited.edited = true
        XCTAssertNil(NightHold.lastWake([edited]) { _ in [0] })
        XCTAssertEqual(NightHold.lastWake([night, nap]) { _ in [0] }, wake)
    }

    func testNoGroupIsNoWake() {
        XCTAssertNil(NightHold.lastWake([]) { _ in [0] })
        XCTAssertNil(NightHold.lastWake([NightHoldBlock(start: 0, end: 60)]) { _ in nil })
    }

    // MARK: whole mornings

    /// Awake 40 minutes, asleep again for two hours. The second sleep joins once it is an hour long.
    func testSplitNightIsHeldUntilTheRealWake() {
        let samples = hr(0, 40, bpm: 75) + hr(40, 160, bpm: 53) + hr(160, 240, bpm: 78)
        func decide(_ minute: Int, lastWake: Int) -> NightHoldDecision {
            NightHold.decide(lastWake: lastWake, restingHr: resting, samples: samples, now: at(minute),
                             releasedWake: state.releasedWake)
        }
        for minute in stride(from: 5, through: 100, by: 5) {
            let d = decide(minute, lastWake: wake)
            XCTAssertTrue(d.isHeld, "minute \(minute)")
            state.record(d, day: "d")
        }
        // Joined: the last wake follows the end of the second sleep while it goes on, then stops at 160.
        for minute in stride(from: 105, through: 160, by: 5) {
            let d = decide(minute, lastWake: at(minute))
            XCTAssertTrue(d.isHeld, "minute \(minute)")
            state.record(d, day: "d")
        }
        XCTAssertTrue(decide(219, lastWake: at(160)).isHeld)
        XCTAssertEqual(decide(220, lastWake: at(160)), .released(lastWake: at(160)))
    }

    /// Awake about an hour, so the first look comes just as sleep returns: heart rate is on its way down but
    /// still 10 to 12 over resting. It stays held every minute until the second sleep joins.
    func testFallingAsleepAgainRightAtTheHourStaysHeld() {
        let samples = hr(0, 50, bpm: 75) + hr(50, 55, bpm: 62) + hr(55, 60, bpm: 60) + hr(60, 200, bpm: 53)
        for minute in 1...119 {
            let d = NightHold.decide(lastWake: wake, restingHr: resting, samples: samples, now: at(minute),
                                     releasedWake: state.releasedWake)
            XCTAssertTrue(d.isHeld, "minute \(minute)")
            state.record(d, day: "d")
        }
        // Joined: the last wake is now the end of the second sleep, and the hour starts again from there.
        XCTAssertTrue(NightHold.decide(lastWake: at(119), restingHr: resting, samples: samples, now: at(120),
                                       releasedWake: state.releasedWake).isHeld)
    }

    func testLyingDownLaterDoesNotPullAReleasedScoreBack() {
        state.record(.released(lastWake: wake), day: "d")
        let samples = hr(0, 80, bpm: 80) + hr(80, 120, bpm: 50)
        XCTAssertTrue(held(samples, now: at(120)))
        XCTAssertFalse(held(samples, now: at(120), released: state.releasedWake))
    }

    /// The detector may move the same wake a little after the release; a new sleep moves it by more than an hour.
    func testOnlyANewSleepRestartsAReleasedNight() {
        state.record(.released(lastWake: wake), day: "d")
        func decide(_ wakeMinute: Int) -> NightHoldDecision {
            NightHold.decide(lastWake: at(wakeMinute), restingHr: resting, samples: [], now: at(wakeMinute + 1),
                             releasedWake: state.releasedWake)
        }
        XCTAssertFalse(decide(60).isHeld)
        XCTAssertTrue(decide(61).isHeld)
    }

    func testReleasedWakeDoesNotCreep() {
        state.record(.released(lastWake: wake), day: "d")
        state.record(.released(lastWake: at(40)), day: "d")
        XCTAssertEqual(state.releasedWake, wake)
        state.record(.released(lastWake: at(90)), day: "d")
        XCTAssertEqual(state.releasedWake, at(90))
    }

    /// A release stamped while the clock was wrong must not switch the hold off until that date, nor block the
    /// next real release from being remembered.
    func testAFutureDatedReleaseIsIgnoredAndReplaced() {
        state.record(.released(lastWake: at(50_000)), day: "x", now: at(50_100))
        XCTAssertTrue(held(hr(0, 30, bpm: 80), now: at(30), released: state.releasedWake))
        state.record(.released(lastWake: wake), day: "d", now: at(60))
        XCTAssertEqual(state.releasedWake, wake)
    }

    // MARK: state and the automatic release

    /// The held wake moved while the watcher slept: not worth a pass until an hour after the new one.
    func testWatcherSkipsAWakeThatMovedToLessThanAnHourAgo() {
        state.record(.held(lastWake: wake), day: "d")
        XCTAssertFalse(state.isWorthChecking(now: at(59)))
        XCTAssertTrue(state.isWorthChecking(now: at(60)))
        state.record(.held(lastWake: at(45)), day: "d")
        XCTAssertFalse(state.isWorthChecking(now: at(60)))
        XCTAssertEqual(state.nextCheck(now: at(60)), at(105))
        // Released by another pass meanwhile: one more look, which refreshes the widget and the hub.
        state.record(.released(lastWake: at(45)), day: "d", now: at(110))
        XCTAssertTrue(state.isWorthChecking(now: at(110)))
    }

    func testStateFollowsTheDecision() {
        XCTAssertFalse(state.isHeld(day: "d"))
        state.record(.held(lastWake: wake), day: "d")
        XCTAssertTrue(state.isHeld(day: "d"))
        XCTAssertFalse(state.isHeld(day: "other"))
        XCTAssertEqual(state.heldWake, wake)
        state.record(.released(lastWake: wake), day: "d")
        XCTAssertFalse(state.isHeld(day: "d"))
        XCTAssertNil(state.heldWake)
        state.record(.held(lastWake: wake), day: "d")
        state.record(.none, day: "next")
        XCTAssertNil(state.heldWake)
    }

    /// The "nothing changed" gates let a pass through only while a held night's cap has passed.
    func testCapIsDueOnlyWhileHeldAndPastTheCap() {
        XCTAssertFalse(state.capIsDue(now: at(500)))
        state.record(.held(lastWake: wake), day: "d")
        XCTAssertFalse(state.capIsDue(now: at(150) - 1))
        XCTAssertTrue(state.capIsDue(now: at(150)))
        state.record(.released(lastWake: wake), day: "d")
        XCTAssertFalse(state.capIsDue(now: at(150)))
    }

    func testNextCheckIsAtTheHourThenEveryTenMinutesThenTheCap() {
        XCTAssertNil(state.nextCheck(now: at(10)))
        state.record(.held(lastWake: wake), day: "d")
        XCTAssertEqual(state.nextCheck(now: at(10)), at(60))
        XCTAssertEqual(state.nextCheck(now: at(60)), at(70))
        XCTAssertEqual(state.nextCheck(now: at(145)), at(150))
        XCTAssertEqual(state.nextCheck(now: at(200)), at(210))
    }

    // MARK: readers of a held row

    /// What `DailyMetric.withNightHeld()` leaves for the hub: nulls for the held scores, everything else as is.
    func testHeldRowIsAValidHubRow() {
        let wire = HubWire.daily(HubBatchBuilder.daily(HubDailyInput(
            day: "2030-01-15", recovery: nil, strain: 12, restingHr: 50, avgHrv: 60, avgSdnn: nil, respRateBpm: nil,
            skinTempDevC: nil, totalSleepMin: nil, efficiency: nil, disturbances: nil, exerciseCount: 0,
            steps: 100, activeKcalEst: nil)))
        for key in ["recovery", "total_sleep_min", "efficiency", "disturbances"] {
            XCTAssertTrue(wire[key] is NSNull, key)
        }
        XCTAssertEqual(wire["resting_hr"] as? Int, 50)
        XCTAssertTrue(JSONSerialization.isValidJSONObject(wire))
    }

    func testWakeAlarmStillGetsARestingHeartRate() {
        XCTAssertEqual(WakeLoopEngine.newestRestingHR([("2030-01-14", 52), ("2030-01-15", 50)]), 50)
        XCTAssertEqual(WakeLoopEngine.newestRestingHR([("2030-01-14", 52), ("2030-01-15", nil)]), 52)
    }
}
