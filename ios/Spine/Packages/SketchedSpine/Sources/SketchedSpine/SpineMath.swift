import CoreGraphics
import Foundation
import simd

// Small pure helpers Home's spine is made of: vectors and the curves through them. Nothing here knows about SwiftUI.

typealias V2 = SIMD2<Double>

extension V2 {
    @inline(__always) init(_ p: CGPoint) { self.init(Double(p.x), Double(p.y)) }
    @inline(__always) var cg: CGPoint { CGPoint(x: x, y: y) }
    @inline(__always) var length: Double { (x * x + y * y).squareRoot() }
}

@inline(__always) func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }

/// The point at `t` (0...1) on the cubic Bezier from `p0` to `p3` with control points `c1` and `c2`.
@inline(__always)
func bezier(_ p0: V2, _ c1: V2, _ c2: V2, _ p3: V2, _ t: Double) -> V2 {
    let u = 1 - t
    return p0 * (u * u * u) + c1 * (3 * u * u * t) + c2 * (3 * u * t * t) + p3 * (t * t * t)
}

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
