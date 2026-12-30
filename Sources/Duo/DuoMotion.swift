import Foundation

/// Full closure is the only event that arms a fresh opening animation.
enum DuoCycle {
    case ready, closed

    static let openMargin = 2.0
    static let closedAngle = 3.0
}

/// The reference spring (fx-xf/duo, see Duo-LICENSE.txt) follows the hinge.
/// At rest the rendered pose survives independently of the display link.
struct DuoMotion {
    static let defaultAngle = 90.0
    static let defaultBlur = 0.65
    static let lockRevealDuration = 0.8
    static let resumeDelta = 0.45
    private static let settleDelay = 0.28

    private(set) var angle: Double
    private var velocity = 0.0
    private var lastChange: Double
    private var raw: Double
    private var stable: Double
    private var lastSignificant: Double
    private var lastStep: Double
    private var start: Double
    private var openingFrom: Double?
    private var lockOpening = false
    private(set) var tilt = 0.0
    private(set) var opacity = 0.0
    private(set) var ended = false
    private(set) var holding = false

    init(angle: Double, now: Double) {
        self.angle = angle
        raw = angle
        stable = angle
        start = now
        lastChange = now
        lastSignificant = now
        lastStep = now
    }

    /// macOS may return the first usable desktop long after the hinge moved.
    /// Start already folded, then let the actual lid limit the reveal on a slow open.
    static func opening(to target: Double, threshold: Double, now: Double, lockScreen: Bool = false) -> Self {
        let from = min(target, max(0, threshold - 52))
        var motion = Self(angle: from, now: now)
        motion.openingFrom = from
        motion.lockOpening = lockScreen
        return motion
    }

    static func shouldStart(from rest: Double, to angle: Double, threshold: Double) -> Bool {
        // Warm up the capture shortly before the visible fold. Ignore ±1° noise.
        (rest >= threshold && angle < threshold) ||
            (abs(angle - rest) >= 2 && (angle < rest ? angle < threshold + 18 : rest < threshold))
    }

    private static func ease(_ x: Double) -> Double {
        let t = min(1, max(0, x))
        return t * t * (3 - 2 * t)
    }

    static func preview(at t: Double, threshold: Double) -> Double {
        let closed = ease((t - 0.08) / 1.15) - ease((t - 1.42) / 1.28)
        return threshold + 2 - min(65, threshold - 5) * closed
    }

    /// Don't integrate the time spent at rest, or replay the opening ramp.
    mutating func resume(now: Double) {
        openingFrom = nil
        lastStep = now
        lastChange = now
        stable = angle
        lastSignificant = now
        holding = false
    }

    mutating func step(_ target: Double, threshold: Double, now: Double, preview: Bool) {
        if holding {
            if target < threshold && abs(target - angle) < Self.resumeDelta { return }
            resume(now: now)
        }
        let dt = min(0.08, max(0, now - lastStep))
        lastStep = now
        if raw != target {
            raw = target
            lastChange = now
        }
        if abs(target - stable) >= Self.resumeDelta {
            stable = target
            lastSignificant = now
        }
        var springTarget = target
        if let from = openingFrom {
            let progress = Self.ease((now - start) / (lockOpening ? Self.lockRevealDuration : 0.46))
            let end = lockOpening ? threshold : threshold + DuoCycle.openMargin
            let limit = from + (end - from) * progress
            springTarget = min(target, limit)
        }
        let slices = max(1, Int(ceil(dt * 120)))
        let slice = dt / Double(slices)
        for _ in 0..<slices {
            let closing = springTarget < angle
            let stiffness = closing ? 900.0 : 420.0
            let damping = closing ? 60.0 : 30.0
            velocity += (-stiffness * (angle - springTarget) - damping * velocity) * slice
            angle += velocity * slice
        }
        let elapsed = now - start
        let appear = openingFrom == nil ? Self.ease(elapsed / 0.105) : 1
        let quiet = now - lastChange >= Self.settleDelay || now - lastSignificant >= 0.5
        // The reveal may still be approaching a stationary lid after wake.
        // Only park after both the projected angle and the spring have settled.
        if !preview && target < threshold && quiet && springTarget == target &&
            abs(angle - target) < 0.12 && abs(velocity) < 2 {
            angle = target
            velocity = 0
            holding = true
        }
        tilt = min(85, max(0, threshold - angle)) * appear
        let revealing = openingFrom != nil && elapsed < (lockOpening ? Self.lockRevealDuration : 0.46)
        let clear = target >= threshold && !revealing &&
            ((openingFrom == nil && quiet) || (openingFrom != nil && tilt < 0.5) ||
             (angle >= threshold && now - lastChange > 0.12))
        ended = preview ? elapsed >= 3.05 : clear
        if ended { tilt = 0 }
        opacity = Self.ease(tilt / 2.5) * appear
    }

    static func selfTest() -> Bool {
        guard !shouldStart(from: 71, to: 72, threshold: 80),
              !shouldStart(from: 120, to: 106, threshold: 80),
              !shouldStart(from: 88, to: 104, threshold: 80),
              shouldStart(from: 104, to: 88, threshold: 80),
              shouldStart(from: 16, to: 21, threshold: 80) else { return false }
        for fps in [30, 60, 120] {
            for threshold in [45.0, 80, 90, 110] {
                var open = Self.opening(to: 120, threshold: threshold, now: 0)
                var previous = 85.0
                for i in 0...fps {
                    let t = Double(i) / Double(fps)
                    open.step(120, threshold: threshold, now: t, preview: false)
                    guard open.tilt <= previous, !open.holding else { return false }
                    if i == 0 && (open.tilt < 40 || open.opacity != 1) { return false }
                    if i == fps / 4 && (open.tilt < 10 || open.tilt >= 52) { return false }
                    previous = open.tilt
                    if open.ended { break }
                }
                guard open.ended, open.tilt == 0, open.opacity == 0 else { return false }
                var lock = Self.opening(to: 120, threshold: threshold, now: 0, lockScreen: true)
                for i in 0...fps {
                    let t = Double(i) / Double(fps)
                    lock.step(120, threshold: threshold, now: t, preview: false)
                    if t < lockRevealDuration && lock.ended { return false }
                    if i == fps * 2 / 3 && lock.tilt < 6 { return false }
                    if lock.ended { break }
                }
                guard lock.ended, !lock.holding, lock.opacity == 0 else { return false }
                var moving = Self.opening(to: 20, threshold: threshold, now: 0, lockScreen: true)
                for i in 0...fps {
                    let t = Double(i) / Double(fps)
                    moving.step(threshold + 3 + t * 10, threshold: threshold, now: t, preview: false)
                    if moving.ended {
                        guard (0.8...0.92).contains(t) else { return false }
                        break
                    }
                }
                guard moving.ended, moving.opacity == 0 else { return false }
            }
            var motion = DuoMotion(angle: 85, now: 0)
            var maxTilt = 0.0
            for i in 0...fps*3 {
                let t = Double(i) / Double(fps)
                let a = Self.preview(at: t, threshold: 80)
                motion.step(a, threshold: 80, now: t, preview: true)
                guard motion.tilt.isFinite, (0...85).contains(motion.tilt),
                      (0...1).contains(motion.opacity) else { return false }
                maxTilt = max(maxTilt, motion.tilt)
            }
            guard maxTilt > 58, motion.tilt == 0 else { return false }
            for lock in [false, true] {
                var fold = lock ? Self.opening(to: 20, threshold: 90, now: 0, lockScreen: true)
                                : Self(angle: 95, now: 0)
                for i in 0...fps * 3 {
                    let t = Double(i) / Double(fps)
                    let target = lock ? 20 + 25 * t / 3 : 95 - 50 * t / 3
                    fold.step(target, threshold: 90, now: t, preview: false)
                    if fold.ended || fold.holding { return false }
                }
                for i in 1...fps {
                    fold.step(45, threshold: 90, now: 3 + Double(i) / Double(fps), preview: false)
                }
                guard fold.holding, fold.angle == 45, fold.tilt == 45, fold.opacity == 1 else { return false }
                fold.step(45.1, threshold: 90, now: 64, preview: false)
                guard fold.holding, fold.angle == 45 else { return false }
                for destination in [25.0, 65] {
                    var next = fold
                    next.step(destination, threshold: 90, now: 65, preview: false)
                    guard !next.holding, next.tilt == 45 else { return false }
                    for i in 1...fps {
                        next.step(destination, threshold: 90, now: 65 + Double(i) / Double(fps), preview: false)
                    }
                    guard next.holding, next.tilt == 90 - destination else { return false }
                    for i in 0...fps {
                        next.step(90, threshold: 90, now: 67 + Double(i) / Double(fps), preview: false)
                        if next.ended { break }
                    }
                    guard next.ended, next.tilt == 0, next.opacity == 0 else { return false }
                }
            }
        }
        return defaultAngle == 90
    }
}
