import CoreGraphics
import Foundation
import simd

// Small pure helpers the Guide is made of: vectors, seeded numbers, smooth noise and damped springs. Nothing here knows
// about SwiftUI, so the simulation can be run (and tested) with no view at all.

typealias V2 = SIMD2<Double>

extension V2 {
    @inline(__always) init(_ p: CGPoint) { self.init(Double(p.x), Double(p.y)) }
    @inline(__always) var cg: CGPoint { CGPoint(x: x, y: y) }
    @inline(__always) var length: Double { (x * x + y * y).squareRoot() }
    /// A quarter turn: (x, y) -> (-y, x).
    @inline(__always) var turned: V2 { V2(-y, x) }
    var isFinite: Bool { x.isFinite && y.isFinite }
}

@inline(__always) func lerp(_ a: Double, _ b: Double, _ t: Double) -> Double { a + (b - a) * t }
@inline(__always) func lerp(_ a: V2, _ b: V2, _ t: Double) -> V2 { a + (b - a) * t }
@inline(__always) func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }
@inline(__always) func clamp01(_ v: Double) -> Double { min(max(v, 0), 1) }
@inline(__always) func smooth(_ t: Double) -> Double { let c = clamp01(t); return c * c * (3 - 2 * c) }
@inline(__always) func smoother(_ t: Double) -> Double { let c = clamp01(t); return c * c * c * (c * (c * 6 - 15) + 10) }
/// 0 below `a`, 1 above `b`, smooth between.
@inline(__always) func ramp(_ v: Double, _ a: Double, _ b: Double) -> Double { smooth((v - a) / (b - a)) }
@inline(__always) func easeOut(_ t: Double) -> Double { let c = 1 - clamp01(t); return 1 - c * c * c }
@inline(__always) func easeIn(_ t: Double) -> Double { let c = clamp01(t); return c * c * c }
/// A bump: 0 at both ends of 0...1, 1 in the middle.
@inline(__always) func bump(_ t: Double) -> Double { let c = clamp01(t); return sin(c * .pi) }

/// The point at `t` (0...1) between `p1` and `p2` on the Catmull-Rom spline through four neighbours.
@inline(__always)
func catmullRom(_ p0: V2, _ p1: V2, _ p2: V2, _ p3: V2, _ t: Double) -> V2 {
    let t2 = t * t
    let t3 = t2 * t
    let a: V2 = p1 * 2.0
    let b: V2 = (p2 - p0) * t
    var c: V2 = p0 * 2.0
    c = c - p1 * 5.0
    c = c + p2 * 4.0
    c = c - p3
    c = c * t2
    var d: V2 = p1 * 3.0
    d = d - p0
    d = d - p2 * 3.0
    d = d + p3
    d = d * t3
    var r: V2 = a + b
    r = r + c
    r = r + d
    return r * 0.5
}

/// Numbers from a seed that always come out the same (splitmix64), for everything that happens "at random" so a run is
/// the same on every machine and every frame rate.
struct GuideRandom {
    private var state: UInt64

    init(seed: UInt64) { state = seed &* 0x9E37_79B9_7F4A_7C15 &+ 0x1234_5678_9ABC_DEF1 }

    mutating func next() -> Double {
        state = state &+ 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(UInt64(1) << 53)
    }

    mutating func range(_ lo: Double, _ hi: Double) -> Double { lo + (hi - lo) * next() }
    /// Roughly bell-shaped, -1...1.
    mutating func bell() -> Double { (next() + next() + next()) / 1.5 - 1 }
    mutating func chance(_ p: Double) -> Bool { next() < p }
}

/// Smooth one-dimensional noise (value noise with a quintic fade), -1...1: its slope never jumps, so what it drives
/// never twitches. `at(x)` moves about one unit of noise per unit of x.
struct GuideNoise {
    let seed: UInt64

    init(seed: UInt64) { self.seed = seed }

    private func lattice(_ i: Int) -> Double {
        var z = UInt64(bitPattern: Int64(i)) &+ seed &* 0x9E37_79B9_7F4A_7C15
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return Double(z >> 11) / Double(UInt64(1) << 53) * 2 - 1
    }

    func at(_ x: Double) -> Double {
        let f = x.rounded(.down)
        let i = Int(f)
        let t = smoother(x - f)
        return lerp(lattice(i), lattice(i + 1), t)
    }

    /// Two octaves: a slow swell with a finer shiver in it.
    func fbm(_ x: Double) -> Double {
        (at(x) * 0.7 + at(x * 2.37 + 11.3) * 0.3)
    }
}

/// A damped spring on one number, stepped at a fixed `dt` (semi-implicit Euler: stable while `omega * dt < 1`).
struct Spring {
    var x: Double
    var v: Double = 0

    init(_ x: Double) { self.x = x }

    @inline(__always)
    mutating func step(to target: Double, omega: Double, zeta: Double, dt: Double) {
        let a = omega * omega * (target - x) - 2 * zeta * omega * v
        v += a * dt
        x += v * dt
    }

    mutating func kick(_ velocity: Double) { v += velocity }
    mutating func set(_ value: Double) { x = value; v = 0 }
    var energy: Double { abs(v) + 0 }
}

/// A damped spring on a point.
struct Spring2 {
    var x: V2
    var v: V2 = .zero

    init(_ x: V2) { self.x = x }

    @inline(__always)
    mutating func step(to target: V2, omega: Double, zeta: Double, dt: Double) {
        let a = omega * omega * (target - x) - 2 * zeta * omega * v
        v += a * dt
        x += v * dt
    }

    mutating func set(_ value: V2) { x = value; v = .zero }
}

/// A damped spring that eases a number toward a target without ever overshooting it (critically damped by default),
/// for the dials that only change when the mood does.
struct Dial {
    var x: Double
    var v: Double = 0

    init(_ x: Double) { self.x = x }

    @inline(__always)
    mutating func step(to target: Double, omega: Double, dt: Double, zeta: Double = 1) {
        let a = omega * omega * (target - x) - 2 * zeta * omega * v
        v += a * dt
        x += v * dt
    }
}

