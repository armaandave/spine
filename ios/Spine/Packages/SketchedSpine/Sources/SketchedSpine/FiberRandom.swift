/// The design's seeded random numbers (`round-3/FIBER.js` `rng`, a mulberry32 started from `seed * 2654435761`), so a
/// post draws the same lines on every launch and every phone.
public struct FiberRandom {
    private var state: UInt32

    public init(seed: UInt32) {
        // JavaScript multiplies in doubles, then keeps the low 32 bits of the integer that results.
        let product = Double(seed) * 2_654_435_761.0
        state = UInt32(truncatingIfNeeded: UInt64(product))
    }

    public mutating func next() -> Double {
        state = state &+ 0x6D2B_79F5
        var t = state
        t = (t ^ (t >> 15)) &* (t | 1)
        t ^= t &+ ((t ^ (t >> 7)) &* (t | 61))
        return Double(t ^ (t >> 14)) / 4_294_967_296.0
    }

    /// The design's string hash: h = 7, then h = h * 31 + each UTF-16 unit, kept to 32 bits.
    public static func hash(_ text: String) -> UInt32 {
        text.utf16.reduce(into: UInt32(7)) { $0 = $0 &* 31 &+ UInt32($1) }
    }
}
