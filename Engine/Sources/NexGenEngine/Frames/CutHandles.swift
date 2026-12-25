import Foundation

/// Cut handles as CONTENT, not post-padding (#213).
///
/// A real edit needs material beyond the visible cut at every fade/crossfade — otherwise the blend has
/// nothing to work with and you can't nudge the cut a couple of frames. Film has it because the camera
/// ran longer; a generation model delivers exactly the seconds ordered. The rejected fixes are freeze
/// frames (`ffmpeg tpad` — two stills fading into each other is AI slop) and "render gross and hope"
/// (the model spreads the action across the whole clip, so nothing is trimmable).
///
/// Instead the model renders the handle as moving frames with an explicit temporal structure: a held
/// beat of micro-motion before the action, and a held pose after. The net duration is the timeline
/// in/out; the gross duration (net + handles) is what the model is asked for and what is billed. This
/// is deterministic — derived from the shot's planned transitions, never left to agent discipline.
public enum CutHandles {
    /// Seconds of overlap material rendered on a handled side. A whole second — a held beat of
    /// micro-motion, long enough to blend a fade and re-cut by a few frames. Kept integer on purpose:
    /// video models order discrete whole-second durations, so a fractional handle would make the gross
    /// duration unorderable. The agent still rounds the gross up to the model's nearest valid duration.
    public static let handleSeconds = 1.0

    /// The pre/post handle seconds for a shot. A side is handled when its planned transition needs one
    /// (`fade`/`crossfade`), or when `forceAll` is set (the global override — the user keeps every shot's
    /// options open at the cost of more billed seconds and looser model inference over the gross time).
    public static func handles(for shot: Shot, forceAll: Bool) -> (pre: Double, post: Double) {
        let pre = (forceAll || shot.transitionIn.needsHandle) ? handleSeconds : 0
        let post = (forceAll || shot.transitionOut.needsHandle) ? handleSeconds : 0
        return (pre, post)
    }

    /// Gross render duration: the net action plus whichever handles this shot carries. Handles are
    /// content, so they are billed — this is what the cost estimate prices.
    public static func grossDuration(for shot: Shot, forceAll: Bool) -> Double {
        let h = handles(for: shot, forceAll: forceAll)
        return shot.durationS + h.pre + h.post
    }

    /// The gross duration as a whole second that can actually be ORDERED. Video models take discrete
    /// whole-second durations, and a beat-derived net is often fractional (e.g. 3.5s), so the raw gross
    /// is frequently unorderable. Any slack from the round-up lands in the handle material, which
    /// is exactly what it is for. The timeline still trims to the net, so the extra never shows.
    public static func orderableGrossDuration(net: Double, pre: Double, post: Double) -> Int {
        max(1, Int((net + pre + post).rounded(.up)))
    }

    public static func orderableGrossDuration(for shot: Shot, forceAll: Bool) -> Int {
        let h = handles(for: shot, forceAll: forceAll)
        return orderableGrossDuration(net: shot.durationS, pre: h.pre, post: h.post)
    }

    /// The length to order for a shot handled on both sides, on a route that offers only `lengths` (nil: any).
    /// When the route can't order the full length, the handle after the shot is dropped first, then the one before.
    /// nil when no offered length covers the shot.
    public static func order(net: Double, lengths: [Int]?) -> (seconds: Int, pre: Double, post: Double)? {
        let attempts: [(pre: Double, post: Double)] = [(handleSeconds, handleSeconds), (handleSeconds, 0), (0, 0)]
        for (pre, post) in attempts {
            let seconds = orderableGrossDuration(net: net, pre: pre, post: post)
            if lengths?.contains(seconds) ?? true {
                return (seconds, pre, min(handleSeconds, Double(seconds) - pre - net))
            }
        }
        guard let seconds = lengths?.filter({ Double($0) >= net }).min() else { return nil }
        let slack = Double(seconds) - net
        let pre = slack >= handleSeconds ? handleSeconds : 0
        return (seconds, pre, min(handleSeconds, slack - pre))
    }

    /// The deterministic temporal instruction handed to the video prompt for a handled shot, so the
    /// model front-/back-loads held micro-motion instead of spreading the action across the gross time.
    /// nil when the shot carries no handle (a plain hard-cut shot renders its net action as before).
    /// Phrased the way a director calls it — "hold … then … and hold".
    public static func temporalStructure(for shot: Shot, forceAll: Bool) -> String? {
        let h = handles(for: shot, forceAll: forceAll)
        return temporalStructure(pre: h.pre, post: h.post)
    }

    public static func temporalStructure(pre: Double, post: Double) -> String? {
        guard pre > 0 || post > 0 else { return nil }
        func secs(_ v: Double) -> String {
            v == v.rounded() ? String(Int(v)) : String(format: "%.2g", v)
        }
        var parts: [String] = []
        if pre > 0 {
            parts.append("Open with \(secs(pre))s of near-stillness — only micro-motion (breath, "
                + "hair, ambient drift), the subject settled before the action")
        }
        parts.append("then the described action")
        if post > 0 {
            parts.append("and end holding the final pose for \(secs(post))s with only micro-motion")
        }
        return parts.joined(separator: ", ") + "."
    }
}
