// Fork-only (phone-hub): what the app shows and saves while today's scores wait (NightHold). Synthetic values.
import XCTest
import WhoopStore
@testable import Strand

final class NightHoldDisplayTests: XCTestCase {
    private func row(_ day: String, sleep: Double?, recovery: Double?) -> DailyMetric {
        DailyMetric(day: day, totalSleepMin: sleep, efficiency: 0.9, deepMin: 60, remMin: 60, lightMin: 240,
                    disturbances: 2, restingHr: 50, avgHrv: 60, recovery: recovery, strain: 12, exerciseCount: 1,
                    steps: 100)
    }

    func testHeldRowDropsSleepAndRecoveryAndKeepsTheRest() {
        let held = row("2030-01-15", sleep: 360, recovery: 70).withNightHeld()
        XCTAssertNil(held.recovery)
        XCTAssertNil(held.totalSleepMin)
        XCTAssertNil(held.efficiency)
        XCTAssertNil(held.disturbances)
        XCTAssertEqual(held.restingHr, 50)
        XCTAssertEqual(held.strain, 12)
        XCTAssertEqual(held.steps, 100)
    }

    func testHeldChargeShowsSettlingNotLastNight() {
        let prior = row("2030-01-14", sleep: 420, recovery: 80)
        let shown = LiquidTodayView.ChargeDisplay.resolve(todayRecovery: nil, priorScored: prior,
                                                          calibrationNights: nil, todayKey: "2030-01-15", held: true)
        XCTAssertEqual(shown, .settling)
        XCTAssertNil(shown.pct)
    }

    /// Before 4 am the held night still moves Today to the new day, so yesterday's score is not on screen.
    func testHeldNightBeforeTheRolloverIsToday() {
        let days = [row("2030-01-14", sleep: 420, recovery: 80), row("2030-01-15", sleep: nil, recovery: nil)]
        XCTAssertEqual(Repository.resolveToday(days: days, logicalKey: "2030-01-14", localKey: "2030-01-15",
                                               isHeld: { $0 == "2030-01-15" })?.day, "2030-01-15")
        XCTAssertEqual(Repository.resolveToday(days: days, logicalKey: "2030-01-14", localKey: "2030-01-15")?.day,
                       "2030-01-14")
    }

    /// The widget, watch and Live Activity all read this anchor: a held night shows a dash, not the last score.
    func testOffAppSurfacesDoNotCarryTheLastScoreWhileHeld() {
        let days = [row("2030-01-14", sleep: 420, recovery: 80), row("2030-01-15", sleep: nil, recovery: nil)]
        let held = Repository.widgetAnchor(days: days, logicalKey: "2030-01-15", localKey: "2030-01-15",
                                           isHeld: { $0 == "2030-01-15" })
        XCTAssertEqual(held?.day, "2030-01-15")
        XCTAssertNil(held?.recovery)
        XCTAssertEqual(Repository.widgetAnchor(days: days, logicalKey: "2030-01-15", localKey: "2030-01-15")?.day,
                       "2030-01-14")
    }

    func testAnEditedRowReplacesTheDetectedOne() {
        let detected = CachedSleepSession(startTs: 1_000, endTs: 20_000, efficiency: nil, restingHr: nil,
                                          avgHrv: nil, stagesJSON: nil)
        let edited = CachedSleepSession(startTs: 1_000, endTs: 25_000, efficiency: nil, restingHr: nil,
                                        avgHrv: nil, stagesJSON: nil, userEdited: true)
        XCTAssertEqual(IntelligenceEngine.nightHoldBlocks(detected: [detected], edited: [edited]),
                       [NightHoldBlock(start: 1_000, end: 25_000, edited: true)])
    }
}
