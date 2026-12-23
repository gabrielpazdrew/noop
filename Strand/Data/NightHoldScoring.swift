// Fork-only (phone-hub). Glue between the scoring pass and the pure rule in NightHold.swift.
import Foundation
import StrandAnalytics
import WhoopStore

extension IntelligenceEngine {
    /// Decide whether today's sleep score and recovery wait. `edited` are the hand-corrected rows for today.
    nonisolated static func nightHoldDecision(
        daily: DailyMetric?, detected: [CachedSleepSession], edited: [CachedSleepSession],
        owner: String, store: WhoopStore, now: Int, offsetSec: Int, habitualMidsleepSec: Int?
    ) async -> NightHoldDecision {
        let blocks = nightHoldBlocks(detected: detected, edited: edited)
        let wake = NightHold.lastWake(blocks) { all in
            SleepStageTotals.mainNightGroupIndices(all.map { .init(start: $0.start, end: $0.end) },
                                                   offsetSec: offsetSec, habitualMidsleepSec: habitualMidsleepSec)
        }
        var samples: [NightHoldSample] = []
        if let wake, now - wake < NightHoldRule.standard.capSec {
            // A failed read holds, like missing heart rate does; the cap still releases it.
            samples = ((try? await store.hrSamples(deviceId: owner, from: wake, to: now, limit: 20_000)) ?? [])
                .map { NightHoldSample(ts: $0.ts, bpm: $0.bpm) }
        }
        return NightHold.decide(lastWake: wake, restingHr: daily?.restingHr, samples: samples, now: now,
                                releasedWake: NightHoldState.shared.releasedWake)
    }

    /// Today's sessions as the hold sees them: an edited row replaces the detected session it overlaps.
    nonisolated static func nightHoldBlocks(detected: [CachedSleepSession],
                                            edited: [CachedSleepSession]) -> [NightHoldBlock] {
        let kept = detected.filter { d in
            !edited.contains { $0.startTs == d.startTs || (d.startTs < $0.endTs && $0.effectiveStartTs < d.endTs) }
        }
        return kept.map { NightHoldBlock(start: $0.effectiveStartTs, end: $0.endTs, edited: $0.userEdited) }
            + edited.map { NightHoldBlock(start: $0.effectiveStartTs, end: $0.endTs, edited: true) }
    }
}

extension DailyMetric {
    /// The row while its night is held: no sleep figures and no recovery. Resting HR and the other overnight
    /// vitals stay, because today's Effort and the wake alarm read the resting HR.
    func withNightHeld() -> DailyMetric {
        DailyMetric(day: day, totalSleepMin: nil, efficiency: nil, deepMin: nil, remMin: nil, lightMin: nil,
                    disturbances: nil, restingHr: restingHr, avgHrv: avgHrv, recovery: nil, strain: strain,
                    exerciseCount: exerciseCount, spo2Pct: spo2Pct, skinTempDevC: skinTempDevC,
                    respRateBpm: respRateBpm, steps: steps, activeKcalEst: activeKcalEst,
                    spo2Red: spo2Red, spo2Ir: spo2Ir, avgSdnn: avgSdnn, skinTempC: skinTempC,
                    sleepHrOnly: nil)
    }
}

extension IntelligenceEngine.Computed {
    func withNightHeld() -> Self {
        Self(day: day, recovery: nil, strain: strain, sleepMin: nil, hrv: hrv, rhr: rhr,
             source: source, confidence: confidence, drivers: [], skinTempRel: skinTempRel)
    }
}

/// Looks again while a night is held, so the release does not wait for some other trigger.
@MainActor
final class NightHoldWatcher {
    /// Runs one scoring pass. Set by AppModel, which also refreshes the off-app surfaces after a release.
    var recheck: (() async -> Void)?
    private var task: Task<Void, Never>?

    func startIfHeld() {
        guard task == nil, NightHoldState.shared.heldWake != nil else { return }
        task = Task { [weak self] in
            while true {
                let now = Int(Date().timeIntervalSince1970)
                guard let next = NightHoldState.shared.nextCheck(now: now) else { break }
                // The continuous clock keeps counting while the phone sleeps; the default one does not.
                try? await Task.sleep(until: .now + .seconds(next - now), clock: .continuous)
                guard let recheck = self?.recheck else { break }
                guard NightHoldState.shared.isWorthChecking(now: Int(Date().timeIntervalSince1970)) else { continue }
                await recheck()
            }
            self?.task = nil
        }
    }
}
