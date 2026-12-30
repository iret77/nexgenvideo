import Foundation

/// Average shot lengths that fit a tempo class. Above `hardCap` a shot is either a deliberate breaker or too long.
struct TempoBand: Sendable, Equatable {
    let label: String
    let minimumBPM: Double
    let aslMin: Double
    let aslMax: Double
    let hardCap: Double

    private static let bands = [
        TempoBand(label: "uptempo dance", minimumBPM: 120, aslMin: 1, aslMax: 2, hardCap: 4),
        TempoBand(label: "midtempo pop", minimumBPM: 90, aslMin: 2, aslMax: 4, hardCap: 6),
        TempoBand(label: "downtempo soul", minimumBPM: 60, aslMin: 3, aslMax: 5, hardCap: 8),
        TempoBand(label: "arthouse slow", minimumBPM: 0, aslMin: 5, aslMax: 8, hardCap: 12),
    ]

    /// One shot per section is by construction longer than a beat shot.
    static func band(bpm: Double, mode: Mode) -> TempoBand {
        let base = bands.first { bpm >= $0.minimumBPM } ?? bands[3]
        guard mode == .section else { return base }
        return TempoBand(label: base.label + ", one shot per section", minimumBPM: base.minimumBPM,
                         aslMin: base.aslMin * 4, aslMax: base.aslMax * 4, hardCap: base.hardCap * 4)
    }
}

enum PlanPacingChecksV1 {
    static func tempo(_ shots: [PlannedShotV1], mode: Mode, bpm: Double?, longTakesApart: Bool) -> [Finding] {
        guard mode != .multicam, let bpm, !shots.isEmpty else { return [] }
        let band = TempoBand.band(bpm: bpm, mode: mode)
        let over = shots.filter { $0.durationSeconds > band.hardCap }
        var out = over.map {
            Finding(.shotOverTempoCap, shotId: $0.id, message: String(
                format: "%.1f s is over %.1f s, the longest shot for %@ at %.1f BPM. Keep it as a deliberate breaker or split it.",
                $0.durationSeconds, band.hardCap, band.label, bpm))
        }
        // Apart, a declared long take is named above and says nothing about the pace of the other shots.
        let paced = shots.filter { !(longTakesApart && $0.isDeclaredLongTake && $0.durationSeconds > band.hardCap) }
        guard !paced.isEmpty else { return out }
        let breakers = paced.filter { $0.durationSeconds > band.hardCap }.count
        let average = paced.map(\.durationSeconds).reduce(0, +) / Double(paced.count)
        if Double(breakers) / Double(paced.count) >= 0.3 {
            out.append(Finding(.pacingTooManyBreakers, message: String(
                format: "\(breakers) of \(paced.count) shots are over %.1f s. %@ expects an average of %.1f to %.1f s, here %.1f s. "
                    + "Split long shots into more single ones.", band.hardCap, band.label, band.aslMin, band.aslMax, average)))
        } else if average > band.aslMax * 1.5 {
            out.append(Finding(.pacingDrift, message: String(
                format: "The average shot has %.1f s; %@ at %.1f BPM expects at most %.1f s.", average, band.label, bpm, band.aslMax)))
        }
        return out
    }

    /// Compares the planned action beats with the shot length. A shot without timed beats says nothing about its density.
    /// `named` are the shots whose length another check already reports.
    static func density(_ shots: [PlannedShotV1], named: Set<String> = []) -> [Finding] {
        shots.compactMap { shot in
            if shot.isDeclaredLongTake, named.contains(shot.id) { return nil }
            let beats = shot.visibleBeats, seconds = shot.durationSeconds
            guard beats > 0, seconds > 0 else { return nil }
            if seconds >= 5, seconds / Double(beats) > 4 {
                return Finding(.shotPacingImplausible, shotId: shot.id, message: String(
                    format: "%.1f s hold \(beats) action beat(s), %.1f s per beat. Shorten or split the shot, or plan more action.",
                    seconds, seconds / Double(beats)))
            }
            if beats >= 3, Double(beats) / seconds >= 0.9 {
                return Finding(.shotPacingImplausible, shotId: shot.id, message: String(
                    format: "%.1f s hold \(beats) action beats, %.2f beats per second. Split the shot or reduce the action.",
                    seconds, Double(beats) / seconds))
            }
            return nil
        }
    }
}
