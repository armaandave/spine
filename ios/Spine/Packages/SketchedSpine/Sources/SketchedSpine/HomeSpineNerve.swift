import CoreGraphics
import Foundation

/// Home's own spine: a ribbon of six fine ivory strands and nothing else, no outline and nothing sticking out. Each strand
/// keeps its own lane across the ribbon. The ribbon turns over once a spindle (44 to 60 points, breathing slowly down the
/// page), gathering softly at each waist (never to a point) and opening into a long clean spindle between, and its strands
/// cross there in a symmetric row of X's, outermost last. The middle strands are brightest and the outer ones fainter, so
/// the edge stays soft. Everything is a function of the absolute phase (`anchor + y`, or an arc plus the shift), so every
/// row and the page top agree on it.
extension HomeSpine {
    // MARK: The ribbon

    /// How much of the envelope's half-width the ribbon takes.
    static let cordShare: CGFloat = 0.9

    /// How many strands, and the layers they are drawn in: one weight class, four depth slots.
    static let strandCount = 6
    static let classes = 1
    static let depths = 4
    /// How far (radians of the ribbon's turn) the outermost strands are behind the middle ones as it turns over.
    static let stagger: CGFloat = 1.15

    /// How many times the ribbon has turned over (once a spindle) by `phase`, from a table integrated once: a spindle
    /// breathes slowly between 44 and 60 points over 960 points, and the table repeats at that period, so every row and
    /// the page top agree on it.
    static let turnPeriod: CGFloat = 960
    static let turnStep: CGFloat = 0.5
    static let turnTable: [CGFloat] = {
        let n = Int(turnPeriod / turnStep)
        var table = [CGFloat](repeating: 0, count: n + 1)
        for i in 1 ... n {
            let p = (CGFloat(i) - 0.5) * turnStep
            let length = 52 + 8 * sin(2 * .pi * p / turnPeriod)
            table[i] = table[i - 1] + turnStep / length
        }
        return table
    }()

    static func homeTurns(_ phase: CGFloat) -> CGFloat {
        let laps = (phase / turnPeriod).rounded(.down)
        let r = (phase - laps * turnPeriod) / turnStep
        let i = min(Int(r), turnTable.count - 2)
        let f = r - CGFloat(i)
        let one = turnTable[turnTable.count - 1]
        return laps * one + turnTable[i] * (1 - f) + turnTable[i + 1] * f
    }

    /// One strand: its share of the ribbon's width (a hair off 1, so no two are quite alike), its lane across the ribbon
    /// (-1 to 1), and how important it is (0 first; mirror strands go together, so what is left where the cord is
    /// squeezed is still symmetric).
    struct Strand {
        var cls = 0
        var amp: CGFloat
        var lane: CGFloat
        var rank: CGFloat
    }

    static let homeStrands: [Strand] = {
        let order = [2, 3, 1, 4, 0, 5]
        return (0 ..< strandCount).map { index in
            let wobble = 1 + 0.05 * (homeUnits(homeHash(index, 5)).0 - 0.5)
            return Strand(
                amp: wobble, lane: (CGFloat(index) - 2.5) / 2.5,
                rank: CGFloat(order.firstIndex(of: index) ?? 0)
            )
        }
    }()

    static let homeRank: [Int] = homeStrands.map { Int($0.rank) }

    static func homeHash(_ a: Int, _ b: Int) -> UInt32 {
        var hash = UInt32(truncatingIfNeeded: a &* 73_856_093) ^ UInt32(truncatingIfNeeded: b &* 19_349_663)
        hash = (hash ^ (hash >> 13)) &* 1_274_126_177
        hash ^= hash >> 16
        return hash
    }

    /// Three numbers in 0...1 from a hash.
    static func homeUnits(_ hash: UInt32) -> (CGFloat, CGFloat, CGFloat) {
        (CGFloat(hash & 0xFFFF) / 65535, CGFloat((hash >> 8) & 0xFFFF) / 65535, CGFloat((hash >> 4) & 0xFFFF) / 65535)
    }

    /// How much wider than the envelope's half-width bone `index` was drawn (`bone`'s own first spreads), so it can be
    /// taken out.
    static func homeRatio(_ index: Int) -> CGFloat {
        var random = Stream(seed: UInt32(truncatingIfNeeded: 1_000_003 &+ index))
        _ = random.next()
        _ = random.next()
        return 1 + (random.next() - 0.5) * 0.22 * Loose.variety
    }

    /// The line's turn at arc `at` (radians a point, positive toward the normal) and the turn that counts as the whole
    /// bend.
    static let homeBendTurn: CGFloat = 0.006
    static func homeTurn(_ line: Line, at: CGFloat) -> CGFloat {
        let a = line.frame(at: at - 16)
        let b = line.frame(at: at + 16)
        let n = line.frame(at: at).normal
        return ((b.tangent.x - a.tangent.x) * n.x + (b.tangent.y - a.tangent.y) * n.y) / 32
    }

    /// The cord at a place: its half-width (`w`), how far into the tail and the bend it is, and the envelope's half-width.
    struct Cord {
        var w: CGFloat
        var tail: CGFloat
        var half: CGFloat
        var bend: CGFloat
    }

    /// The cord at `s`, among `bones`: its half-width is the envelope's, taken smoothly between the bones' middles
    /// (without each bone's own spread). `tail` and `bend` say how far into the tail and the bend `s` is, and `below` how
    /// far under the tail's tip.
    static func homeSpread(
        at s: CGFloat, bones: [Bone], cursor: inout Int, tail: CGFloat = 0, bend: CGFloat = 0, below: CGFloat = 1000
    ) -> Cord {
        var k = min(max(cursor, 0), bones.count - 1)
        while k < bones.count - 1, bones[k + 1].a <= s { k += 1 }
        while k > 0, bones[k].a > s { k -= 1 }
        cursor = k
        let b = bones[k]
        let nb = s < b.c ? (k > 0 ? bones[k - 1] : b) : (k + 1 < bones.count ? bones[k + 1] : b)
        let gap = abs(nb.c - b.c)
        let u = gap > 1e-6 ? clamp(abs(s - b.c) / gap, 0, 1) : 0
        let half = (b.W / homeRatio(b.index)) * (1 - u) + (nb.W / homeRatio(nb.index)) * u
        let w = cordShare * (1 + 0.17 * smoothstep((half - 4.6) / 2.4)) * half * (1 - 0.12 * tail * tail)
            * (1 + 1.6 * tail * (1 - tail)) * (0.58 + 0.42 * smoothstep(below / 28))
        return Cord(w: w, tail: tail, half: half, bend: bend)
    }

    /// How wide a squeezed cord is drawn at a place `scale` of its size: a little more than the scale, and easing to its
    /// whole size without a shoulder, so the end gathers in over more points and does not spike.
    static func homeTaper(_ scale: CGFloat) -> CGFloat {
        scale >= 1 ? 1 : max(scale * (2 - scale), 0)
    }

    static let depthWidth: [CGFloat] = [0.5, 0.6, 0.72, 0.86]
    static let depthOpacity: [CGFloat] = [0.24, 0.42, 0.64, 0.88]
    static let classWidth: [CGFloat] = [1]
    static let classOpacity: [CGFloat] = [1]

    /// The strands' samples, in layers of (depth, class) (`layers[depth * classes + class]`), runs joined where they change.
    struct HomeLines {
        var layers = [[[CGPoint]]](repeating: [], count: depths * classes)
        /// Whether each strand is out (not drawn) at its last sample.
        private var out = [Bool](repeating: true, count: strandCount)
        /// Every strand's samples (a point and its depth slot, nil where it is out), kept until `finish` so short stubs can go.
        private var samples = [[(point: CGPoint, depth: Int)?]](repeating: [], count: strandCount)
        private var raw = [CGPoint?](repeating: nil, count: strandCount)
        /// The order strands drop out in where the drawing is squeezed (a spine taken in by a held mark).
        private static let rank = homeRank
        private static let dropStep: [CGFloat] = rank.map { let t = 0.12 + 0.05 * CGFloat($0); return t * t }
        /// A run of fewer samples than this, between two gaps, is a stub and is not drawn.
        private static let minRun = 14

        /// Lays every strand's samples out as runs (joined where the depth slot changes), dropping stubs; call once after
        /// the last sample.
        mutating func finish() {
            for index in 0 ..< strandCount {
                let list = samples[index]
                var i = 0
                while i < list.count {
                    guard list[i] != nil else { i += 1; continue }
                    var j = i
                    while j < list.count, list[j] != nil { j += 1 }
                    // A run at the very start or end of the samples may go on past them, so it is kept.
                    if j - i >= Self.minRun || i == 0 || j == list.count {
                        var run: [CGPoint] = []
                        var slot = -1
                        for k in i ..< j {
                            guard let sample = list[k] else { continue }
                            if sample.depth != slot {
                                if run.count > 1, slot >= 0 { layers[slot * classes + homeStrands[index].cls].append(run) }
                                let joint = run.last
                                run.removeAll(keepingCapacity: true)
                                if let joint, slot >= 0 { run.append(joint) }
                                slot = sample.depth
                            }
                            run.append(sample.point)
                        }
                        if run.count > 1, slot >= 0 { layers[slot * classes + homeStrands[index].cls].append(run) }
                    }
                    i = j
                }
            }
        }

        /// Adds strand `index`'s next sample, drawn at `point`. `local` is where it is in the cord's own coordinates
        /// (across, and along the line), which say how squeezed it is there: by them, not by where the line has carried it,
        /// so a line that bends a little differently draws the cord just the same.
        mutating func add(_ point: CGPoint, local: CGPoint? = nil, fibre index: Int, depth: CGFloat?) {
            let here = local ?? point
            let step = raw[index].map { ($0.x - here.x) * ($0.x - here.x) + ($0.y - here.y) * ($0.y - here.y) } ?? 1
            raw[index] = here
            // Once out, a strand comes back only when there is clear room, so it never flickers into stubs.
            let limit = out[index] ? Self.dropStep[index] * 2.2 : Self.dropStep[index]
            guard step >= limit, let depth else {
                samples[index].append(nil)
                out[index] = true
                return
            }
            out[index] = false
            // Where the drawing is squeezed, a strand eases in: faint and fine first, so it never starts as a blunt stub.
            let room = smoothstep((step / Self.dropStep[index] - 1) / 4)
            samples[index].append((point, min(depths - 1, Int(max(depth, 0) * (0.2 + 0.8 * room) * CGFloat(depths)))))
        }
    }

    /// A strand's place across the ribbon and how near it is (0 far, 1 near) at `phase`: one wave, the ribbon's width
    /// gathering softly to a waist every `spindle` points and opening between. `depth` is nil where the ribbon is too
    /// narrow for it (the squeezed end); a strand that is going fades through the faintest depth first.
    static func homeStrand(_ index: Int, cord g: Cord, phase: CGFloat) -> (x: CGFloat, depth: CGFloat?) {
        let s = homeStrands[index]
        let rank = s.rank
        let need = rank < 2 ? 0 : (0.3 + 0.15 * (rank - 2)) * (1 - 0.9 * g.tail)
        let vis = rank < 2 ? clamp(g.w / 0.5, 0, 1) : clamp((g.w - need) / 0.6, 0, 1)
        guard vis > 0.04 else { return (0, nil) }
        // The ribbon turns over once per `spindle`: it is narrowest edge-on (the waist), widest face-on. Each strand has its
        // own lane across it and is a little ahead or behind its neighbours (`stagger`), so as the ribbon turns over the
        // strands cross one lane-pair after another, outermost last, in a row of X's that is the same each time.
        let lane = s.lane
        let base = .pi * homeTurns(phase)
        let angle = base + stagger * abs(lane)
        let turn = cos(angle)
        // The ribbon as a whole gathers softly to about half its width at the waist and never to a point.
        let floor = 0.64 + 0.2 * (1 - smoothstep((g.half - 4.2) / 2.8)) + 0.1 * g.bend
        let gather = 1 - (1 - (floor + (1 - floor) * cos(base) * cos(base))) * (1 - g.tail)
        let feed = 1 + 0.32 * (1 - smoothstep((g.half - 4.2) / 1.6))
        let x = g.w * feed * gather * s.amp * lane * turn * (0.5 + 0.5 * vis)
        // How near a strand is is its own (the middle ones are brightest, the outer ones fainter, so the ribbon's edge is
        // soft), so a strand is one weight along its whole length.
        let depth = (0.99 - 0.5 * abs(lane)) * (0.94 + 0.06 * cos(base))
        return (x, (0.14 + 0.86 * depth) * vis * vis * (3 - 2 * vis))
    }
}
