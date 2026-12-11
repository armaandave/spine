import CoreGraphics
import Foundation

/// Home's own spine: a cable of sixteen fine ivory strands and nothing else, no outline and nothing sticking out. They lie
/// in four sub-bundles that spiral round the cord's axis, each strand with its own pitch drifting slowly, so from the front
/// they cross in long shallow X's that gather and part; the near side of each turn is brighter and heavier than the far,
/// three brighter carriers run the whole way, and the lesser strands leave where the cord grows slim. Everything is seeded
/// by place (a bone's index, or the absolute phase), so every row and the page top agree on it.
extension HomeSpine {
    // MARK: The cord

    /// How much of the envelope's half-width the cord itself takes, and the least it narrows to down the feed.
    static let cordShare: CGFloat = 0.94
    static let cordFloor: CGFloat = 2.2

    /// How many strands the cord is laid from, and their classes (five weights, the carriers' the heaviest) and depth
    /// slots (far to near).
    static let strandCount = 16
    static let classes = 5
    static let carriers = [1, 6, 11]
    static let depths = 6

    /// One strand of the lay: it spirals round the cord's axis, so from the front it weaves across and back.
    struct Strand {
        var cls: Int
        var amp: CGFloat
        var pitch: CGFloat
        var phase: CGFloat
        var drift: CGFloat
        var driftLength: CGFloat
        var driftPhase: CGFloat
        var drift2: CGFloat = 0
        var drift2Length: CGFloat = 100
        var drift2Phase: CGFloat = 0
        var rank: CGFloat = 0
        var handCos: CGFloat = 1
        var handSin: CGFloat = 0
        var pressCos: CGFloat
        var pressSin: CGFloat

        func phased(rank: Int) -> Strand {
            var out = self
            out.rank = CGFloat(rank)
            out.handCos = cos(driftPhase)
            out.handSin = sin(driftPhase)
            return out
        }

        /// The strand's near side is turned by `shift` radians (its own, a hand's pressure), as a cosine and sine.
        func pressed(_ shift: CGFloat) -> Strand {
            var out = self
            out.pressCos = cos(shift * 1.3)
            out.pressSin = sin(shift * 1.3)
            return out
        }
    }

    /// The strands (seed 41), in four sub-bundles that twist with a pitch of their own, so they gather and part.
    static let homeStrands: [Strand] = {
        var random = Stream(seed: 41)
        let groups = 4
        let groupPitch = (0 ..< groups).map { 38 + 44 * (CGFloat($0) + random.next() * 0.8) / CGFloat(groups) }
        let groupPhase = (0 ..< groups).map { _ in random.next() * tau }
        let groupAmp = (0 ..< groups).map { _ in 0.7 + 0.3 * random.next() }
        // Classes dealt so each sub-bundle has a mix.
        var deal = (0 ..< strandCount).map { $0 % 4 }
        for i in stride(from: deal.count - 1, to: 0, by: -1) {
            deal.swapAt(i, Int(random.next() * CGFloat(i + 1)) % (i + 1))
        }
        return (0 ..< strandCount).map { index in
            let g = index % groups
            let amp = min(1, groupAmp[g] * (0.6 + 0.5 * random.next()))
            let pitch = groupPitch[g] * (1 + (random.next() - 0.5) * 0.52)
            let phase = groupPhase[g] + (random.next() - 0.5) * 3.0
            var strand = Strand(
                cls: carriers.contains(index) ? 4 : deal[index], amp: amp, pitch: pitch, phase: phase,
                drift: 0.2 + 0.56 * random.next(), driftLength: 170 + random.next() * 150, driftPhase: random.next() * tau,
                pressCos: 0, pressSin: 0
            )
            // A number the design drew here and no longer uses, still drawn so every strand after it is as designed.
            _ = random.next()
            strand.drift2 = 0.08 + 0.21 * random.next()
            strand.drift2Length = 61 + random.next() * 47
            strand.drift2Phase = random.next() * tau
            return strand.pressed(random.next() - 0.5).phased(rank: homeRank[index])
        }
    }()

    /// How important each strand is (0 first): the carriers, then the rest in a seeded scatter. The finer ones leave first
    /// where the cord narrows.
    static let homeRank: [Int] = {
        var rest = (0 ..< strandCount).filter { !carriers.contains($0) }
        rest.sort { homeHash($0, 77) < homeHash($1, 77) }
        var rank = [Int](repeating: 0, count: strandCount)
        for (k, i) in carriers.enumerated() { rank[i] = k }
        for (k, i) in rest.enumerated() { rank[i] = carriers.count + k }
        return rank
    }()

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

    /// The long swell of the cord at bone-place `q` (a bone's index plus how far down it): three slow sines that never
    /// line up, so the cord widens and narrows over three to seven bones at a time.
    static func homeSwell(_ q: CGFloat) -> CGFloat {
        // The place is warped by a slower wave and the depth breathes, so no two lenses share a length or a depth.
        let w = q + 1.9 * sin(q / 17.3 * tau + 0.7) + 0.8 * sin(q / 7.9 * tau + 4.1)
        let depth = 0.82 + 0.3 * sin(q / 23.1 * tau + 2.0)
        let wave = 0.66 * sin(w / 6.6 * tau + 1.1) + 0.17 * sin(w / 3.7 * tau + 2.3) + 0.1 * sin(w / 11.3 * tau + 0.4)
        return min(0.63 + 0.5 * depth * wave, 1.02)
    }

    /// How much of the swell's contrast a cord of this half-width keeps: down the slim feed it is a little calmer.
    static func homeCalm(_ half: CGFloat) -> CGFloat {
        0.72 + 0.28 * smoothstep((half - 4.2) / 2.8)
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

    /// A soft waist at each disc, each its own depth: the cord never narrows to more than about 90 percent of itself there.
    static func homeWaist(_ q: CGFloat) -> CGFloat {
        let nearest = q.rounded()
        let d = abs(q - nearest)
        let depth = 0.04 + 0.12 * homeUnits(homeHash(Int(nearest), 11)).0
        let soft = 0.5 + 0.5 * cos(.pi * clamp(d / 0.36, 0, 1))
        return 1 - depth * soft * soft
    }

    /// The cord's half-width at bone-place `q`, where the envelope's half-width is `half`.
    static func homeCord(q: CGFloat, half: CGFloat, tail: CGFloat = 0, bend: CGFloat = 0) -> CGFloat {
        let waist = 1 - (1 - homeWaist(q)) * (1 - 0.8 * bend)
        let raw = cordShare * (1 + 0.17 * smoothstep((half - 4.6) / 2.4)) * half * (1 + (1 - tail) * (1 - 0.7 * bend) * homeCalm(half) * (homeSwell(q) - 1)) * waist
        // Down the slim feed the cord never narrows past a few hairlines: a smooth floor, so it does not become one rod.
        let floor = cordFloor * smoothstep((half - 2.6) / 1.4) * (1 - tail)
        let k: CGFloat = 0.4
        return floor > 0 ? 0.5 * (raw + floor + (((raw - floor) * (raw - floor)) + k * k).squareRoot()) : raw
    }

    /// The cord at a place: its half-width (`w`), how far into the tail it is (`tail`, 1 at its tip), the envelope's
    /// half-width there (`half`) and the bones' small ripple in every strand's turn (`ripple`).
    struct Cord {
        var w: CGFloat
        var tail: CGFloat
        var half: CGFloat
        var ripple: CGFloat
    }

    /// The cord at `s`, among `bones`: its half-width is the envelope's, taken smoothly between the bones' middles
    /// (without each bone's own spread), times the swell and the waist. `tail` and `bend` say how far into the tail and
    /// the bend `s` is, and `below` how far under the tail's tip.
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
        let q = CGFloat(b.index) + clamp((s - b.a) / b.p, 0, 1)
        let w = homeCord(q: q, half: half, tail: tail, bend: bend) * (1 - 0.12 * tail * tail) * (1 + 1.6 * tail * (1 - tail))
            * (0.58 + 0.42 * smoothstep(below / 28))
        return Cord(w: w, tail: tail, half: half, ripple: 0.09 * sin(q * tau + 1.6 * sin(q * 1.37 + 0.5)))
    }

    /// How wide a squeezed cord is drawn at a place `scale` of its size: a little more than the scale, and easing to its
    /// whole size without a shoulder, so the end gathers in over more points and does not spike.
    static func homeTaper(_ scale: CGFloat) -> CGFloat {
        scale >= 1 ? 1 : max(scale * (2 - scale), 0)
    }

    static let depthWidth: [CGFloat] = [0.8, 0.9, 1.0, 1.08, 1.18, 1.28]
    static let depthOpacity: [CGFloat] = [0.2, 0.46, 0.62, 0.78, 0.94, 1.1]
    static let classWidth: [CGFloat] = [0.42, 0.48, 0.54, 0.6, 0.7]
    static let classOpacity: [CGFloat] = [0.7, 0.78, 0.86, 0.92, 0.96]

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
        private static let dropStep: [CGFloat] = rank.map { let t = 0.06 + 0.032 * CGFloat($0); return t * t }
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

    /// A strand's place across the cord and how near it is (0 far, 1 near): it spirals round the axis, its pitch
    /// drifting slowly, so it weaves across the full width and back. `depth` is nil where the cord is too narrow for it;
    /// a strand that is going fades through the faintest depth first, so none ends abruptly.
    static func homeStrand(_ index: Int, cord g: Cord, phase: CGFloat) -> (x: CGFloat, depth: CGFloat?) {
        let s = homeStrands[index]
        let rank = s.rank
        // The cord must be wide enough for the strand: the lesser ones fade over half a point and go.
        let need = rank < 3 ? 0 : (0.4 + 0.1 * (rank - 3)) * (1 - 0.9 * g.tail)
        var vis = rank < 3 ? clamp(g.w / 0.5, 0, 1) : clamp((g.w - need) / 0.6, 0, 1)
        // The last four lie only in the wide cord between the posters and the bend: down the slim feed the count is steady.
        if rank >= 12 { vis = min(vis, max(smoothstep((g.half - 5) / 1.2), g.tail)) }
        guard vis > 0.04 else { return (0, nil) }
        let turns = phase / s.pitch + s.drift * sin(phase / s.driftLength + s.driftPhase)
            + s.drift2 * sin(phase / s.drift2Length + s.drift2Phase)
        // The bones' own soft rhythm, a small ripple in the turn.
        let theta = turns * tau + s.phase + g.ripple
        let sine = sin(theta)
        let near = cos(theta)
        // A small quicker wobble of the pen, so no strand is a true sine.
        let hand = 0.04 * (sine * (3 - 4 * sine * sine) * s.handCos + near * (4 * near * near - 3) * s.handSin)
        let gather = 0.84 + 0.16 * smoothstep((g.half - 4.5) / 2.2)
        var depth = clamp(0.5 + 0.5 * (near * s.pressCos + sine * s.pressSin), 0, 0.999)
        if s.cls == 4 { depth = 0.5 + 0.5 * depth }
        // A strand that is still coming in or going lies nearer the axis, so none hovers alone at the cord's edge, and so
        // does the far side of a strand, so a faint one never hangs out beside the cord.
        let x = g.w * gather * (0.5 + 0.5 * vis) * (0.9 + 0.1 * depth) * (s.amp * sine * (1 + 0.05 * near) + hand)
        return (x, (0.18 + 0.82 * depth) * vis * vis * (3 - 2 * vis))
    }
}
