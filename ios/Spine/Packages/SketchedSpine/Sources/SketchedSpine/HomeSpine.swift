import CoreGraphics
import Foundation

/// The main cord as a spine (round 8, "Sketched by hand", its "Loose" look, `round-8e/hand.js`): vertebrae seen from
/// behind, each one drawn on its own in a few loose pencil strokes that overlap, wander off the line and overshoot their
/// ends, the side away from the light gone over again and hatched, and now and then a few searching strokes around it.
/// Nine fibres run through the bones: gathered at each disc, wide inside each bone, parting around each spinous drop, a
/// pair of them trading places here and there. Two faint construction lines run down the whole length, the way a drawing
/// starts.
///
/// The line is the cord's: out of the mark's tail, one soft S into the page's middle, straight down between the two groups
/// of posters, one long soft S-bend to the left edge, then straight down it through the whole feed. The bones come out of
/// the tail small, are at their widest between the inner posters and through the bend, and settle to the feed's width down
/// the left edge. No two are alike: each has its own length, width, tilt, wings, drop and disc, and its own strokes, all
/// from numbers seeded by its place, so the spine is the same on every launch.
///
/// The bones are counted from the page top's bottom edge, on a scale of one bone per pitch (`boundary`): bone 0 starts
/// there, give or take, the feed's run on down from it and the top's up from it to the mark. So each of the feed's rows,
/// drawn in its own small canvas, draws the same bones as the rows around it and as the top where they meet, and the
/// fibres' waves run on a phase that counts the same on both sides of every seam.
public enum HomeSpine {
    static let tau = CGFloat.pi * 2
    /// The phase at the page top's bottom edge, which is the top edge of the feed's first row; it counts up the feed's y.
    public static let anchor: CGFloat = 4000
    /// How far apart the centre line's samples are, in points of arc.
    public static let step: CGFloat = 2
    /// The bones' half-width down the feed, and a bone's length there with its disc: one bone per 10 points.
    static let feedHalf: CGFloat = 5
    public static let feedPitch: CGFloat = 10
    /// How far a bone's strokes can reach past its own length: a canvas draws every bone within this of its edges.
    public static let reach: CGFloat = 6
    /// At the feed's end the fibres run on this far past the last bone, gathered, and stop.
    public static let endRoom: CGFloat = 6

    /// A bone's length, with its disc, for its half-width: about twice as long as it is wide, never under 10 points.
    public static func pitch(half: CGFloat) -> CGFloat {
        max(10, 1.95 * half)
    }

    // MARK: The look

    /// Round 8's "Loose" (`lookHand` in `round-8e/hand.js`).
    enum Loose {
        /// How much each bone differs from the next (the design's `V`).
        static let variety: CGFloat = 1.5
        /// The pencil strokes of a bone's outline.
        static let outline = Strokes(count: 5, overlap: 0.05, overshoot: 1.6, wander: 0.34, offset: 0.45, skip: 0.1)
        /// How often a bone gets a few searching strokes around it.
        static let search: CGFloat = 0.8
        /// The fibres' second, shorter wobble.
        static let wobble: CGFloat = 0.06
        /// The searching strokes: three, further off the line and wandering more, half of them left out.
        static let searching = Strokes(
            count: 3, overlap: 0, overshoot: outline.overshoot, wander: outline.wander * 1.6, offset: 1.6, skip: 0.55
        )
    }

    /// How an outline is drawn in strokes (the design's `strokesK` options): how many (`n`), how far they run past each
    /// other as a share of the outline (`ov`), how far they overshoot their ends (`os`), how far they wander off the line
    /// (`amp`) and how far each one sits off it (`off`), both in points at a 6 pt bone, and how often one is left out.
    struct Strokes {
        var count: Int
        var overlap: CGFloat
        var overshoot: CGFloat
        var wander: CGFloat
        var offset: CGFloat
        var skip: CGFloat
    }

    /// The design's seeded numbers (`FiberRandom`), as CGFloat.
    struct Stream {
        private var random: FiberRandom

        init(seed: UInt32) {
            random = FiberRandom(seed: seed)
        }

        mutating func next() -> CGFloat {
            CGFloat(random.next())
        }
    }

    // MARK: The bones

    /// One vertebra: where it is on the line and the numbers that make it its own (the design's `mkBonesK`). Lengths are
    /// points of arc along the line (down the feed, points of y); the rest is in the bone's own units.
    public struct Bone: Equatable {
        /// Its number: 0 at the page top's bottom edge, give or take, the feed's after it and the top's before it.
        public var index: Int
        /// Where it starts (`a`), its length with its disc (`p`) and its middle (`c`).
        public var a: CGFloat
        public var p: CGFloat
        public var c: CGFloat
        /// Its half-width (`W`), its body's length (`h`) and its disc's (`g`).
        public var W: CGFloat
        public var h: CGFloat
        public var g: CGFloat
        /// How far it is turned, and how far it sits off the line (in half-widths).
        public var tilt: CGFloat
        public var dx: CGFloat
        /// Its wings, left and right: how far each reaches (in half-widths), and how high it sits and how thick it is (in
        /// body lengths).
        public var rL: CGFloat
        public var rR: CGFloat
        public var uL: CGFloat
        public var uR: CGFloat
        public var tL: CGFloat
        public var tR: CGFloat
        /// Its waist (in half-widths), and how far its top and its bottom bulge (in body lengths).
        public var waist: CGFloat
        public var bt: CGFloat
        public var bb: CGFloat
        /// Its spinous drop: its length (in body lengths), its width (in half-widths) and its lean (radians).
        public var dLen: CGFloat
        public var dWid: CGFloat
        public var dLean: CGFloat
        /// The fibres in it: how tight they gather at its discs, how wide they spread inside it, how unevenly, where they
        /// are widest, and which pair trades places in it (-1: none).
        public var pinch: CGFloat
        public var wk: CGFloat
        public var asym: CGFloat
        public var peak: CGFloat
        public var swap: Int
        /// The seed of its strokes.
        public var seed: UInt32
    }

    private static func seed(_ index: Int) -> UInt32 {
        UInt32(truncatingIfNeeded: 1_000_003 &+ index)
    }

    /// Where bone `index` starts, in bones from the page top's bottom edge: its number, give or take a little, so the
    /// bones are not all one length.
    static func boundary(_ index: Int) -> CGFloat {
        var random = Stream(seed: seed(index))
        return CGFloat(index) + (random.next() - 0.5) * 0.184 * Loose.variety
    }

    /// Bone `index`, from `a` to `a + p` along the line, where the spine's half-width at its middle is `half`.
    static func bone(_ index: Int, a: CGFloat, p: CGFloat, half: CGFloat) -> Bone {
        var random = Stream(seed: seed(index))
        // Its start (`boundary`).
        _ = random.next()
        let variety = Loose.variety
        func spread(_ amount: CGFloat) -> CGFloat {
            (random.next() - 0.5) * amount * variety
        }
        let gk = 0.14 + random.next() * 0.1
        let W = half * (1 + spread(0.22))
        let tilt = spread(0.12)
        let dx = spread(0.14)
        let rL = 1.5 + spread(0.4)
        let rR = 1.5 + spread(0.4)
        let uL = clamp(-0.33 + spread(0.14), -0.4, -0.22)
        let uR = clamp(-0.33 + spread(0.14), -0.4, -0.22)
        let tL = 0.23 + spread(0.1)
        let tR = 0.23 + spread(0.1)
        let waist = 0.86 + spread(0.1)
        let bt = 0.02 + spread(0.05)
        let bb = 0.02 + spread(0.05)
        let dLen = 0.44 + spread(0.16)
        let dWid = 0.16 + spread(0.06)
        let dLean = spread(0.2)
        let pinch = clamp(0.12 + spread(0.14), 0.05, 0.24)
        let wk = 1.12 + spread(0.2)
        let asym = spread(0.26)
        let peak = spread(0.5)
        let swap = random.next() < 0.4 ? Int(random.next() * 8) : -1
        let seed = UInt32(random.next() * 1e9)
        return Bone(
            index: index, a: a, p: p, c: a + p / 2, W: W, h: (1 - gk) * p, g: gk * p, tilt: tilt, dx: dx,
            rL: rL, rR: rR, uL: uL, uR: uR, tL: tL, tR: tR, waist: waist, bt: bt, bb: bb,
            dLen: dLen, dWid: dWid, dLean: dLean, pinch: pinch, wk: wk, asym: asym, peak: peak, swap: swap, seed: seed
        )
    }

    /// Bone `index` of the feed, where the spine runs straight down the left edge at its feed width: `a` is points under
    /// the page top's bottom edge.
    public static func feedBone(_ index: Int) -> Bone {
        let a = boundary(index) * feedPitch
        return bone(index, a: a, p: boundary(index + 1) * feedPitch - a, half: feedHalf)
    }

    // MARK: A bone's strokes

    /// A bone's strokes, in its own coordinates (x across, to the right; y along, down the line; 0 at its middle), in the
    /// design's four groups: every stroke thin, the middle of each stroke again (heavier on the side away from the light),
    /// and the searching strokes and the hatching.
    public struct Sketch: Equatable {
        public enum Kind: Int {
            case thin, light, heavy, extra
        }

        public struct Group: Equatable {
            public var kind: Kind
            public var width: CGFloat
            public var opacity: CGFloat
            public var lines: [[CGPoint]]
        }

        public var groups: [Group]
    }

    /// The design's `lookHand`, for one bone: its outline in a few strokes, its drop in two, then its searching strokes and
    /// its hatching.
    public static func sketch(_ b: Bone) -> Sketch {
        var random = Stream(seed: b.seed)
        let k = clamp(b.W / 6, 0.45, 1.1)
        let dense = loop(outline(b, &random), 5).map { tilted($0, b) }
        var strokes = pencil(dense, &random, Loose.outline, k)
        for line in drop(b, &random, k) {
            strokes.append(line.map { tilted($0, b) })
        }
        var thin: [[CGPoint]] = []
        var light: [[CGPoint]] = []
        var heavy: [[CGPoint]] = []
        for line in strokes {
            thin.append(line)
            let m = line.count
            let lower = Int((CGFloat(m) * 0.16).rounded(.down))
            let upper = min(Int((CGFloat(m) * 0.84).rounded(.up)), m)
            guard upper - lower >= 2 else { continue }
            let core = Array(line[lower ..< upper])
            let across = line.reduce(0) { $0 + $1.x } / CGFloat(m)
            let along = line.reduce(0) { $0 + $1.y } / CGFloat(m)
            if across > 0.12 * b.W || along > 0.3 * b.h {
                heavy.append(core)
            } else {
                light.append(core)
            }
        }
        var extra: [[CGPoint]] = []
        if random.next() < Loose.search {
            extra += pencil(dense, &random, Loose.searching, k)
        }
        if b.W > 3.6 {
            // A few short diagonals down the side away from the light, and two ticks under its wing.
            let count = 2 + Int(random.next() * 3)
            let u0 = (-0.12 + random.next() * 0.1) * b.h
            for j in 0 ..< count {
                let u = u0 + CGFloat(j) * (0.9 + random.next() * 0.4)
                let v0 = (0.48 + random.next() * 0.1) * b.W
                let length = (0.26 + random.next() * 0.14) * b.W
                extra.append([
                    tilted(CGPoint(x: v0, y: u + 0.45 * length), b), tilted(CGPoint(x: v0 + length * 0.8, y: u - 0.15 * length), b),
                ])
            }
            let wing = b.uR + b.tR / 2
            for j in 0 ..< 2 {
                let v0 = (1.06 + CGFloat(j) * 0.18 + random.next() * 0.06) * b.W
                extra.append([
                    tilted(CGPoint(x: v0, y: (wing + 0.03) * b.h + 1.6 * k), b),
                    tilted(CGPoint(x: v0 + 0.16 * b.W, y: (wing + 0.03) * b.h), b),
                ])
            }
        }
        let thinWidth = 0.34 + random.next() * 0.06
        let thinOpacity = 0.4 + random.next() * 0.1
        var groups = [Sketch.Group(kind: .thin, width: thinWidth, opacity: thinOpacity, lines: thin)]
        if !light.isEmpty {
            let width = 0.46 + random.next() * 0.12
            let opacity = 0.44 + random.next() * 0.14
            groups.append(Sketch.Group(kind: .light, width: width, opacity: opacity, lines: light))
        }
        if !heavy.isEmpty {
            let width = 0.62 + random.next() * 0.16
            let opacity = 0.58 + random.next() * 0.14
            groups.append(Sketch.Group(kind: .heavy, width: width, opacity: opacity, lines: heavy))
        }
        if !extra.isEmpty {
            let opacity = 0.28 + random.next() * 0.1
            groups.append(Sketch.Group(kind: .extra, width: 0.34, opacity: opacity, lines: extra))
        }
        return Sketch(groups: groups)
    }

    /// The bone's outline as a closed control polygon, before its tilt (`bonePolyK`): a block, a little waisted, with a
    /// short thick wing high on each side, every point a little off.
    static func outline(_ b: Bone, _ random: inout Stream) -> [CGPoint] {
        let W = b.W
        let a = b.h
        func side(_ sd: CGFloat, _ reach: CGFloat, _ ut: CGFloat, _ th: CGFloat) -> [CGPoint] {
            let points: [(CGFloat, CGFloat)] = [
                (0.92 * W, -0.47 * a), (1.0 * W, (ut - 0.05) * a), (1.24 * W, (ut - 0.07) * a),
                ((reach - 0.15) * W, (ut - th / 2) * a), (reach * W, ut * a), ((reach - 0.06) * W, (ut + th / 2) * a),
                (1.24 * W, (ut + 0.16) * a), (0.97 * W, (ut + 0.26) * a), (b.waist * W, 0.12 * a),
                ((b.waist + 0.04) * W, 0.34 * a), (0.78 * W, 0.49 * a),
            ]
            return points.map { CGPoint(x: sd * $0.0, y: $0.1) }
        }
        let right = side(1, b.rR, b.uR, b.tR)
        let left = Array(side(-1, b.rL, b.uL, b.tL).reversed())
        let top = -(0.51 + b.bt) * a
        let bottom = (0.51 + b.bb) * a
        let points = [CGPoint(x: -0.36 * W, y: top), CGPoint(x: 0.36 * W, y: top)] + right
            + [CGPoint(x: 0.36 * W, y: bottom), CGPoint(x: -0.36 * W, y: bottom)] + left
        var out: [CGPoint] = []
        out.reserveCapacity(points.count)
        for point in points {
            let x = point.x + (random.next() - 0.5) * 0.07 * W * Loose.variety
            let y = point.y + (random.next() - 0.5) * 0.05 * a * Loose.variety
            out.append(CGPoint(x: x, y: y))
        }
        return out
    }

    /// A point of the bone turned by its tilt and moved off the line by its `dx` (`tiltK`).
    static func tilted(_ q: CGPoint, _ b: Bone) -> CGPoint {
        let c = cos(b.tilt)
        let s = sin(b.tilt)
        return CGPoint(x: q.x * c - q.y * s + b.dx * b.W, y: q.x * s + q.y * c)
    }

    /// A closed Catmull-Rom loop through `points`, `k` samples per segment (`loopPts`).
    static func loop(_ points: [CGPoint], _ k: Int) -> [CGPoint] {
        let n = points.count
        var out: [CGPoint] = []
        out.reserveCapacity(n * k)
        for i in 0 ..< n {
            let p0 = points[(i - 1 + n) % n]
            let p1 = points[i]
            let p2 = points[(i + 1) % n]
            let p3 = points[(i + 2) % n]
            for j in 0 ..< k {
                out.append(catmullRom(V2(p0), V2(p1), V2(p2), V2(p3), Double(j) / Double(k)).cg)
            }
        }
        return out
    }

    /// JavaScript's `Math.round`: halves go up.
    private static func jsRound(_ value: CGFloat) -> Int {
        Int((value + 0.5).rounded(.down))
    }

    /// A closed outline split into a few strokes that overlap, wander off the line and overshoot their ends (`strokesK`).
    static func pencil(_ dense: [CGPoint], _ random: inout Stream, _ o: Strokes, _ k: CGFloat) -> [[CGPoint]] {
        let n = dense.count
        let r0 = random.next()
        var cuts: [CGFloat] = []
        for j in 0 ..< o.count {
            let jitter = (random.next() - 0.5) * 0.5 / CGFloat(o.count)
            cuts.append((r0 + CGFloat(j) / CGFloat(o.count) + jitter + 1).truncatingRemainder(dividingBy: 1))
        }
        cuts.sort()
        func extend(_ p: CGPoint, from q: CGPoint, by length: CGFloat) -> CGPoint {
            var l = hypot(p.x - q.x, p.y - q.y)
            if l == 0 { l = 1 }
            return CGPoint(x: p.x + (p.x - q.x) / l * length, y: p.y + (p.y - q.y) / l * length)
        }
        var out: [[CGPoint]] = []
        for j in 0 ..< o.count {
            if o.skip > 0, random.next() < o.skip { continue }
            let i0 = jsRound((cuts[j] - o.overlap * random.next()) * CGFloat(n))
            let next = j + 1 < o.count ? cuts[j + 1] : cuts[0] + 1
            let i1 = jsRound((next + o.overlap * random.next()) * CGFloat(n))
            let amp = o.wander * k * (0.5 + random.next())
            let ph1 = random.next() * tau
            let ph2 = random.next() * tau
            let off0 = (random.next() - 0.5) * o.offset * k
            var points: [CGPoint] = []
            if i1 >= i0 {
                points.reserveCapacity(i1 - i0 + 3)
                for i in i0 ... i1 {
                    let ii = ((i % n) + n) % n
                    let a = dense[(ii - 1 + n) % n]
                    let c = dense[(ii + 1) % n]
                    var l = hypot(c.x - a.x, c.y - a.y)
                    if l == 0 { l = 1 }
                    let t = CGFloat(i - i0) / CGFloat(max(1, i1 - i0))
                    let d = off0 + amp * (0.6 * sin(tau * 1.3 * t + ph1) + 0.4 * sin(tau * 2.7 * t + ph2))
                    points.append(CGPoint(x: dense[ii].x + (c.y - a.y) / l * d, y: dense[ii].y - (c.x - a.x) / l * d))
                }
            }
            if points.count > 3 {
                let first = extend(points[0], from: points[2], by: o.overshoot * k * (0.4 + random.next()))
                points.insert(first, at: 0)
                let last = extend(
                    points[points.count - 1], from: points[points.count - 3], by: o.overshoot * k * (0.4 + random.next())
                )
                points.append(last)
            }
            out.append(points)
        }
        return out
    }

    /// The spinous drop's half-width `q` of the way down it: round at the top, tapering to its tip (`dropProfK`).
    private static func dropProfile(_ b: Bone, _ q: CGFloat) -> CGFloat {
        let m = b.dWid * b.W
        if q < 0.36 {
            let r = (0.36 - q) / 0.36
            return m * sqrt(max(0, 1 - r * r))
        }
        return m * pow(max(0, 1 - (q - 0.36) / 0.64), 1.25)
    }

    /// Where the drop starts and ends, from the bone's middle.
    private static func dropSpan(_ b: Bone) -> (start: CGFloat, end: CGFloat) {
        (-0.08 * b.h, (-0.08 + b.dLen * 0.95) * b.h)
    }

    /// The drop's half-width `u` along from the bone's middle (0 outside it).
    static func dropWidth(_ b: Bone, _ u: CGFloat) -> CGFloat {
        let span = dropSpan(b)
        guard u > span.start, u < span.end else { return 0 }
        return dropProfile(b, (u - span.start) / (span.end - span.start))
    }

    /// The drop in two strokes, one down each side, crossing past the tip (`dropStrokesK`).
    static func drop(_ b: Bone, _ random: inout Stream, _ k: CGFloat) -> [[CGPoint]] {
        let span = dropSpan(b)
        let length = span.end - span.start
        let c = cos(b.dLean)
        let s = sin(b.dLean)
        var out: [[CGPoint]] = []
        for sd in [CGFloat(1), -1] {
            var points: [CGPoint] = []
            var q = 0.02 + random.next() * 0.06
            while q <= 1.0001 {
                points.append(CGPoint(x: sd * dropProfile(b, q), y: span.start + q * length))
                q += 0.08
            }
            points.append(CGPoint(x: -sd * 0.3 * k, y: span.end + (0.4 + random.next() * 0.6) * k))
            var leaned: [CGPoint] = []
            leaned.reserveCapacity(points.count)
            for p in points {
                let x = p.x * c - (p.y - span.start) * s + (random.next() - 0.5) * 0.12 * k
                leaned.append(CGPoint(x: x, y: p.x * s + (p.y - span.start) * c + span.start))
            }
            out.append(leaned)
        }
        return out
    }

    // MARK: The fibres

    /// How the fibres spread at a place along the spine (`geoK`): the middle they spread about (`c`), how far (`w`), the
    /// drop they part around (`tw`), how far the outer ones reach toward the wings (`wb`), how unevenly (`asym`), and the
    /// pair trading places (`swap`) and how far through it they are (`sw`).
    public struct Spread {
        public var c: CGFloat
        public var w: CGFloat
        public var tw: CGFloat
        public var wb: CGFloat
        public var asym: CGFloat
        public var swap: Int
        public var sw: CGFloat
    }

    /// The spread at `s`, among `bones` (in order down the line), by each bone's own numbers: gathered at each disc by
    /// that disc's own amount, wide inside each bone. `cursor` is where the last look ended, so walking down is quick.
    /// `rounding` (a share of the bone's length; 0 is Home's own) rounds off the point where the opening is widest: for
    /// a bone with a long rise it is a corner, a pixel across at Home's size.
    public static func spread(at s: CGFloat, bones: [Bone], cursor: inout Int, rounding: CGFloat = 0) -> Spread {
        var k = min(max(cursor, 0), bones.count - 1)
        while k < bones.count - 1, bones[k + 1].a <= s { k += 1 }
        while k > 0, bones[k].a > s { k -= 1 }
        cursor = k
        let b = bones[k]
        let top = b.c - b.h / 2
        let bottom = b.c + b.h / 2
        let nb = s < b.c ? (k > 0 ? bones[k - 1] : b) : (k + 1 < bones.count ? bones[k + 1] : b)
        let meanW = 0.5 * (b.W + nb.W)
        let t = (s - top) / b.h
        var inside = min(s - top, bottom - s)
        if rounding > 0, inside > 0 { inside = smoothMin(s - top, bottom - s, rounding * b.h) }
        let gap = 0.5 * (b.pinch + nb.pinch) * meanW
        let wide = b.W * (0.6 + 0.1 * (2 * t - 1) * (2 * t - 1)) * b.wk
        let rise = 0.55 * (s < b.c ? 1 + b.peak : 1 - b.peak)
        let e = inside <= 0 ? 0 : smoothstep(inside / (clamp(rise, 0.25, 0.9) * b.h))
        var tw = dropWidth(b, s - b.c)
        if k > 0, s < b.c {
            tw = max(tw, dropWidth(bones[k - 1], s - bones[k - 1].c))
        }
        let wingAt = 0.5 * (b.uL + b.uR)
        let x = (s - (b.c + wingAt * b.h)) / (0.17 * b.h)
        let c = 0.5 * (b.dx * b.W + nb.dx * nb.W) + (b.dx * b.W - 0.5 * (b.dx * b.W + nb.dx * nb.W)) * e
        let sw: CGFloat
        if b.swap >= 0, inside > 0 {
            let sine = sin(.pi * clamp(t, 0, 1))
            sw = sine * sine
        } else {
            sw = 0
        }
        return Spread(
            c: c, w: gap + (wide - gap) * e, tw: tw, wb: 0.3 * b.W * exp(-x * x), asym: b.asym * e, swap: b.swap, sw: sw
        )
    }

    /// What a fibre keeps all the way down: its place across the spine, its stroke, and its two wobbles.
    public struct Fibre: Sendable {
        public var base: CGFloat
        public var width: CGFloat
        public var opacity: CGFloat
        public var period: CGFloat
        public var phase: CGFloat
        public var period2: CGFloat
        public var phase2: CGFloat
    }

    /// The nine fibres (seed 17): the same places, strokes and wobbles as the cord's.
    public static let fibres: [Fibre] = {
        var random = Stream(seed: 17)
        let count = 9
        let bases = (0 ..< count).map { -1 + 2 * CGFloat($0) / CGFloat(count - 1) + (random.next() - 0.5) * 0.08 }
        return bases.map { base in
            let width = 0.38 + random.next() * 0.42
            let opacity = 0.34 + random.next() * 0.46
            let period = 150 + random.next() * 140
            let phase = random.next() * tau
            let period2 = 36 + random.next() * 40
            let phase2 = random.next() * tau
            return Fibre(
                base: base, width: width, opacity: opacity, period: period, phase: phase, period2: period2, phase2: phase2
            )
        }
    }()

    /// Fibre `index`'s offset from the centre line where the spread is `g`, at `phase` (`fibresK`): its place across, widened
    /// unevenly, its two wobbles, the outer ones reaching toward the wings, and parted around the drop.
    public static func offset(fibre index: Int, spread g: Spread, phase: CGFloat) -> CGFloat {
        let fibre = fibres[index]
        var base = fibre.base
        if g.sw > 0, g.swap == index, index + 1 < fibres.count {
            base = fibre.base + (fibres[index + 1].base - fibre.base) * g.sw
        }
        if g.sw > 0, g.swap == index - 1, index > 0 {
            base = fibre.base + (fibres[index - 1].base - fibre.base) * g.sw
        }
        let outer = max(0, (abs(fibre.base) - 0.6) / 0.4)
        let side: CGFloat = fibre.base < 0 ? -1 : 1
        var v = g.w * 0.94 * base * (1 + (base > 0 ? 1 : -1) * g.asym)
            + g.w * (0.07 * sin(phase / fibre.period * tau + fibre.phase)
                + Loose.wobble * sin(phase / fibre.period2 * tau + fibre.phase2))
            + side * g.wb * outer
        if g.tw > 0 {
            let m = g.tw + 0.45
            let room = max(m + 0.1, abs(v), g.w)
            v = (v < 0 ? -1 : 1) * (m + abs(v) * (room - m) / room)
        }
        return g.c + v
    }

    // MARK: The construction lines

    /// The two faint construction lines (`guideK`): one down the middle, one 6.5 pt to its right, each wandering on two
    /// slow sines.
    struct ConstructionLine {
        var offset: CGFloat
        var phase: CGFloat
        var phase2: CGFloat
        var opacity: CGFloat
    }

    static let guides: [ConstructionLine] = [guide(offset: 0, seed: 901, opacity: 0.16), guide(offset: 6.5, seed: 907, opacity: 0.11)]
    static let guideWidth: CGFloat = 0.4
    /// The construction lines' samples are this far apart.
    static let guideStep: CGFloat = 3

    private static func guide(offset: CGFloat, seed: UInt32, opacity: CGFloat) -> ConstructionLine {
        var random = Stream(seed: seed)
        let phase = random.next() * tau
        let phase2 = random.next() * tau
        return ConstructionLine(offset: offset, phase: phase, phase2: phase2, opacity: opacity)
    }

    static func offset(guide: ConstructionLine, phase: CGFloat) -> CGFloat {
        guide.offset + 0.5 * sin(phase / 230 * tau + guide.phase) + 0.3 * sin(phase / 71 * tau + guide.phase2)
    }

    // MARK: Width

    /// How wide the spine is: its bones' half-width at `s` points of arc from the line's start, given where the mark's
    /// tail ends (`tip`), where the bend starts and ends, and where the page top ends (`end`): 2.2 at the tail, 7.4 from 43
    /// pt under the tail's tip, between the inner posters and through the bend, settling to the feed's 5 a little past the
    /// bend.
    public struct Envelope {
        public var tip: CGFloat
        public var bendStart: CGFloat
        public var bendEnd: CGFloat
        public var end: CGFloat

        public init(tip: CGFloat, bendStart: CGFloat, bendEnd: CGFloat, end: CGFloat) {
            self.tip = tip
            self.bendStart = bendStart
            self.bendEnd = bendEnd
            self.end = end
        }

        static let tail: CGFloat = 2.2
        static let full: CGFloat = 7.4

        /// Where it has settled to the feed's width: 36 pt past the bend, and always 30 pt before the page top ends, so
        /// the bones that meet the feed are the feed's.
        private var settled: CGFloat {
            max(min(bendEnd + 36, end - 30), bendEnd - 7)
        }

        private var keys: [(at: CGFloat, value: CGFloat)] {
            var keys: [(at: CGFloat, value: CGFloat)] = [
                (tip - 3, Self.tail), (tip + 43, Self.full), (bendStart - 6, Self.full), (bendEnd - 8, Self.full),
                (settled, HomeSpine.feedHalf),
            ]
            for index in keys.indices.dropFirst() where keys[index].at < keys[index - 1].at {
                keys[index].at = keys[index - 1].at
            }
            return keys
        }

        public func half(_ s: CGFloat) -> CGFloat {
            HomeSpine.keyframes(s, keys)
        }
    }

    // MARK: The centre line

    /// The spine's centre line, sampled every `step` points of arc, each sample with its unit tangent (down the line).
    public struct Line {
        public var points: [CGPoint]
        public var tangents: [CGPoint]
        /// The arcs where the bend starts and ends, and where the page top's bottom edge is (`endY`).
        public var bendStart: CGFloat
        public var bendEnd: CGFloat
        public var end: CGFloat

        /// The point, the unit tangent and the normal (to the right, going down) at arc `s`, between samples (`getP`).
        func frame(at s: CGFloat) -> Frame {
            let f = min(max(s / HomeSpine.step, 0), CGFloat(points.count) - 1.001)
            let i = Int(f.rounded(.down))
            let t = f - CGFloat(i)
            let a = points[i]
            let b = points[i + 1]
            let tx = tangents[i].x + (tangents[i + 1].x - tangents[i].x) * t
            let ty = tangents[i].y + (tangents[i + 1].y - tangents[i].y) * t
            let l = max(hypot(tx, ty), 1e-6)
            return Frame(
                point: CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t), tangent: CGPoint(x: tx / l, y: ty / l)
            )
        }

        /// The arc where the line is `y` down the page (the line only ever runs down it), between samples.
        public func arc(atY y: CGFloat) -> CGFloat {
            guard let first = points.first, y > first.y else { return 0 }
            var low = 0
            var high = points.count - 1
            guard y < points[high].y else { return CGFloat(high) * HomeSpine.step }
            while high - low > 1 {
                let mid = (low + high) / 2
                if points[mid].y <= y { low = mid } else { high = mid }
            }
            let t = (y - points[low].y) / max(points[high].y - points[low].y, 1e-6)
            return (CGFloat(low) + t) * HomeSpine.step
        }

        /// The line from arc `arc` on: what is left of it once a mark riding it has taken in all above that.
        public func dropping(_ arc: CGFloat) -> Line {
            guard arc > 0 else { return self }
            let total = CGFloat(points.count - 1) * HomeSpine.step
            var kept: [CGPoint] = []
            var turns: [CGPoint] = []
            var s = arc
            while s <= total {
                let f = frame(at: s)
                kept.append(f.point)
                turns.append(f.tangent)
                s += HomeSpine.step
            }
            return Line(points: kept, tangents: turns, bendStart: bendStart - arc, bendEnd: bendEnd - arc, end: end - arc)
        }
    }

    /// A place on the spine: where it is, and which way the spine runs there.
    struct Frame {
        var point: CGPoint
        var tangent: CGPoint

        /// To the right, going down.
        var normal: CGPoint {
            CGPoint(x: tangent.y, y: -tangent.x)
        }

        /// A point of the spine's own coordinates (x across, y along), placed here.
        func place(_ p: CGPoint) -> CGPoint {
            CGPoint(
                x: point.x + normal.x * p.x + tangent.x * p.y,
                y: point.y + normal.y * p.x + tangent.y * p.y
            )
        }
    }

    /// How far below the tail's tip the line has settled into the page's middle.
    static let settleLength: CGFloat = 70

    /// The S-bend's control reaches, as shares of its height: longer at the top, so it keeps to the middle while it passes
    /// In progress's heading and its small caps (even "Find something" on a 375 pt phone, with 6 pt to spare), shorter at
    /// the bottom. Its turns are about 28 pt round at the top and 13 pt at the bottom at 430 pt.
    static let bendTopReach: CGFloat = 0.66
    static let bendBottomReach: CGFloat = 0.44

    /// Where the line is straight again when the bend's end is pulled out of its place: this far under that place. And the
    /// control reaches of the curve between the two, as shares of its height.
    static let pullFoot: CGFloat = 26
    static let pullTopReach: CGFloat = 0.5
    static let pullBottomReach: CGFloat = 1

    /// The line from `start` (just inside the mark's tail): one gentle S into the page's middle `centerX`, straight down to
    /// `bendStart`, one long soft S-bend to `edgeX`, ending at `bendEnd`, then straight down `edgeX` past `endY` (the page
    /// top's bottom edge). `pull` is how far the bend's end has been pulled out of its place: the line comes back from there to
    /// `edgeX` in a curve.
    public static func line(
        start: CGPoint, tailY: CGFloat, centerX: CGFloat, edgeX: CGFloat, bendStart: CGFloat, bendEnd: CGFloat, endY: CGFloat,
        pull: CGVector = .zero
    ) -> Line {
        var raw: [CGPoint] = [start]
        let settled = max(min(tailY + settleLength, bendStart), start.y + 1)
        let s1 = CGPoint(x: start.x, y: start.y + (settled - start.y) * 0.5)
        let s2 = CGPoint(x: centerX, y: settled - (settled - start.y) * 0.5)
        let s3 = CGPoint(x: centerX, y: settled)
        for index in 1 ... 24 {
            raw.append(cubic(start, s1, s2, s3, CGFloat(index) / 24))
        }
        var y = settled + 2
        while y < bendStart {
            raw.append(CGPoint(x: centerX, y: y))
            y += 2
        }
        let corner = CGPoint(x: edgeX + pull.dx, y: bendEnd + pull.dy)
        let height = max(corner.y - bendStart, 0)
        let b0 = CGPoint(x: centerX, y: bendStart)
        let b1 = CGPoint(x: centerX, y: bendStart + height * bendTopReach)
        let b2 = CGPoint(x: corner.x, y: corner.y - height * bendBottomReach)
        let bendFirst = raw.count
        for index in 0 ... 80 {
            raw.append(cubic(b0, b1, b2, corner, CGFloat(index) / 80))
        }
        let bendLast = raw.count - 1
        var foot = corner
        if pull != .zero {
            foot = CGPoint(x: edgeX, y: bendEnd + pullFoot)
            let back = foot.y - corner.y
            let c1 = CGPoint(x: corner.x, y: corner.y + back * pullTopReach)
            let c2 = CGPoint(x: edgeX, y: foot.y - back * pullBottomReach)
            for index in 1 ... 60 {
                raw.append(cubic(corner, c1, c2, foot, CGFloat(index) / 60))
            }
        }
        let footLast = raw.count - 1
        y = foot.y + 2
        // On past the end, so the bones and fibres that cross the page top's bottom edge have a line under them.
        while y <= max(endY, foot.y) + 4 * feedPitch {
            raw.append(CGPoint(x: edgeX, y: y))
            y += 2
        }
        var cumulative: [CGFloat] = [0]
        for index in 1 ..< raw.count {
            cumulative.append(cumulative[index - 1] + hypot(raw[index].x - raw[index - 1].x, raw[index].y - raw[index - 1].y))
        }
        let total = cumulative[cumulative.count - 1]
        var points: [CGPoint] = []
        var cursor = 1
        var s: CGFloat = 0
        while s <= total {
            while cursor < raw.count - 1, cumulative[cursor] < s {
                cursor += 1
            }
            let span = max(cumulative[cursor] - cumulative[cursor - 1], 1e-6)
            let t = (s - cumulative[cursor - 1]) / span
            points.append(CGPoint(
                x: raw[cursor - 1].x + (raw[cursor].x - raw[cursor - 1].x) * t,
                y: raw[cursor - 1].y + (raw[cursor].y - raw[cursor - 1].y) * t
            ))
            s += step
        }
        let tangents = points.indices.map { index -> CGPoint in
            let a = points[max(index - 1, 0)]
            let b = points[min(index + 1, points.count - 1)]
            let length = max(hypot(b.x - a.x, b.y - a.y), 1e-6)
            return CGPoint(x: (b.x - a.x) / length, y: (b.y - a.y) / length)
        }
        // The arc at `endY`: the line is straight down from its foot.
        let end = cumulative[footLast] + max(endY - foot.y, 0)
        return Line(
            points: points, tangents: tangents, bendStart: cumulative[bendFirst], bendEnd: cumulative[bendLast], end: end
        )
    }

    private static func cubic(_ a: CGPoint, _ b: CGPoint, _ c: CGPoint, _ d: CGPoint, _ t: CGFloat) -> CGPoint {
        bezier(V2(a), V2(b), V2(c), V2(d), Double(t)).cg
    }

    /// Where the S-bend of `line` (its end in its place) is `y` down the page: straight above it, `centerX`; below it,
    /// `edgeX`. The bend only ever runs down the page, so there is one such point.
    public static func bendPoint(y: CGFloat, centerX: CGFloat, edgeX: CGFloat, bendStart: CGFloat, bendEnd: CGFloat) -> CGPoint {
        guard y > bendStart else { return CGPoint(x: centerX, y: y) }
        guard y < bendEnd else { return CGPoint(x: edgeX, y: y) }
        let height = bendEnd - bendStart
        let b0 = CGPoint(x: centerX, y: bendStart)
        let b1 = CGPoint(x: centerX, y: bendStart + height * bendTopReach)
        let b2 = CGPoint(x: edgeX, y: bendEnd - height * bendBottomReach)
        let b3 = CGPoint(x: edgeX, y: bendEnd)
        var low: CGFloat = 0
        var high: CGFloat = 1
        for _ in 0 ..< 40 {
            let mid = (low + high) / 2
            if cubic(b0, b1, b2, b3, mid).y < y { low = mid } else { high = mid }
        }
        return CGPoint(x: cubic(b0, b1, b2, b3, (low + high) / 2).x, y: y)
    }

    // MARK: The page top's bones

    /// The page top's bones along a line whose spine is `envelope` wide, from the mark's tail to the one that holds the
    /// page top's bottom edge, and one more for the fibres there. They are counted up from the bottom edge, each as long as
    /// its width asks, so the ones there are the feed's own; the top few are stretched a little (or the next one taken in)
    /// so the first starts right at the tail's tip.
    public static func topBones(envelope: Envelope) -> [Bone] {
        let end = envelope.end
        let tip = envelope.tip
        // The bone scale at each whole point up from the bottom edge: `scale[j]` is at arc `end - j`.
        let count = max(Int(end.rounded(.down)), 1)
        var scale = [CGFloat](repeating: 0, count: count + 1)
        for j in 1 ... count {
            scale[j] = scale[j - 1] - 1 / pitch(half: envelope.half(end - CGFloat(j) + 0.5))
        }
        // The arc where the scale reads `b`: below the bottom edge the feed's, above the line's start its first pitch.
        func arc(_ b: CGFloat) -> CGFloat {
            if b >= 0 { return end + b * feedPitch }
            if b <= scale[count] { return end - CGFloat(count) - (scale[count] - b) * pitch(half: envelope.half(0)) }
            var low = 0
            var high = count
            while high - low > 1 {
                let mid = (low + high) / 2
                if scale[mid] >= b { low = mid } else { high = mid }
            }
            return end - CGFloat(low) - (scale[low] - b) / max(scale[low] - scale[high], 1e-9)
        }
        // The last bone that starts above the bottom edge's reach; it holds the edge.
        var last = 0
        while arc(boundary(last + 1)) < end + reach { last += 1 }
        while last > -100_000, arc(boundary(last)) >= end + reach { last -= 1 }
        // Up to the tail: the first bone that starts at or under its tip.
        var first = last
        while arc(boundary(first - 1)) >= tip { first -= 1 }
        // The tip falls inside a gap: take in the bone above it and squeeze, or stretch the first, whichever is less.
        if tip - arc(boundary(first - 1)) < arc(boundary(first)) - tip { first -= 1 }
        let stretchEnd = min(first + 6, last)
        let from = arc(boundary(first))
        let to = arc(boundary(stretchEnd))
        func pinned(_ s: CGFloat) -> CGFloat {
            guard s < to, to - from > 1e-6 else { return s }
            return tip + (s - from) * (to - tip) / (to - from)
        }
        var bones: [Bone] = []
        bones.reserveCapacity(last - first + 2)
        for index in first ... last + 1 {
            let a = pinned(arc(boundary(index)))
            let e = pinned(arc(boundary(index + 1)))
            bones.append(bone(index, a: a, p: e - a, half: envelope.half(a + (e - a) / 2)))
        }
        return bones
    }

    // MARK: Drawings

    /// What the spine draws, in layers of one stroke width and opacity: every fibre and construction line its own, the
    /// bones' strokes gathered by their group, width and opacity (each to 0.04), so a canvas draws a few dozen paths.
    public struct Drawing {
        public struct Layer {
            public var width: CGFloat
            public var opacity: CGFloat
            public var lines: [[CGPoint]]

            /// The layer's lines as one path.
            public var path: CGPath {
                let path = CGMutablePath()
                for line in lines where line.count > 1 {
                    path.addLines(between: line)
                }
                return path
            }
        }

        public var layers: [Layer] = []
    }

    /// Collects strokes into a drawing's layers.
    private struct Collector {
        private var slots: [Int: Int] = [:]
        private(set) var drawing = Drawing()

        mutating func add(_ lines: [[CGPoint]], key: Int, width: CGFloat, opacity: CGFloat) {
            guard !lines.isEmpty else { return }
            if let slot = slots[key] {
                drawing.layers[slot].lines += lines
            } else {
                slots[key] = drawing.layers.count
                drawing.layers.append(Drawing.Layer(width: width, opacity: opacity, lines: lines))
            }
        }

        mutating func add(_ sketch: Sketch, fade: CGFloat = 1, placing place: ([CGPoint]) -> [CGPoint]) {
            for group in sketch.groups {
                let width = (group.width / 0.04).rounded()
                let opacity = (group.opacity * fade / 0.04).rounded()
                guard opacity > 0 else { continue }
                add(
                    group.lines.map(place), key: 1000 + group.kind.rawValue * 10000 + Int(width) * 100 + Int(opacity),
                    width: width * 0.04, opacity: opacity * 0.04
                )
            }
        }
    }

    /// How much of the spine's free end a whip swings out.
    static let whipLength: CGFloat = 150

    /// How the spine's free end is taken in when the line has grown shorter than the spine: the mark held at the top of the
    /// screen as Home scrolls, the page coming up to it. Whatever the line would carry up past the tail's tip is drawn into
    /// it instead: within `zone` of `tip` (an arc of the line) every bone and fibre is smaller, and closer to the next, the
    /// nearer it is to the tip, so the bones slide up into the tail getting smaller and are gone there.
    public struct Intake: Equatable, Sendable {
        /// The arc of the line where the spine is gone, and how far below it the bones start to get smaller.
        public var tip: CGFloat
        public var zone: CGFloat

        public init(tip: CGFloat, zone: CGFloat) {
            self.tip = tip
            self.zone = zone
        }

        /// A bone is gone by the time it is this small, and whole from this size up.
        static let goneScale: CGFloat = 0.05
        static let wholeScale: CGFloat = 0.18
        /// And it is gone this close to the tip, whatever its size.
        static let goneRoom: CGFloat = 2

        /// Where a place the line would carry to arc `x` is drawn, and how big it is there, with the intake `weight` of the
        /// way in (0: as the line carries it; 1: all of it within the zone). Fully in, the drawn arc is the tip plus `zone`
        /// times the size, so each place is shrunk by just as much as it is squeezed toward the tip: the bones keep touching.
        public func place(_ x: CGFloat, weight: CGFloat) -> (at: CGFloat, scale: CGFloat) {
            let from = tip + zone
            guard weight > 0, x < from else { return (x, 1) }
            let e = exp((x - from) / zone)
            return (x + weight * (tip + zone * e - x), 1 + weight * (e - 1))
        }

        /// How much of a bone drawn at arc `at`, at `scale` of its size, is still to be seen: it fades out as it gets small,
        /// and as it reaches the tip.
        func shown(at: CGFloat, scale: CGFloat) -> CGFloat {
            smoothstep((scale - Self.goneScale) / (Self.wholeScale - Self.goneScale)) * smoothstep((at - tip) / Self.goneRoom)
        }
    }

    /// The spine of the page top along `line`, which ends (`line.end`) at the page top's bottom edge. `envelope` is the
    /// spine at rest, and so are its bones: as a tile opens or closes, it is the same spine and is only carried, every bone
    /// and fibre as it was drawn. It hangs from the page top's bottom edge, so a line that has grown longer pulls its free
    /// end down from the mark. `reel` is how much of it is wound up at the end of the bend, once that is off the screen:
    /// all above it has been drawn that much further down the line. `whip` swings its free end out, to the right going down.
    /// `intake`: a line shorter than the spine takes its free end in at the mark's tail (`Intake`), as much more of it the
    /// shorter the line is, so a line as long as the spine draws it as at rest.
    public static func top(
        line: Line, envelope: Envelope, reel: CGFloat = 0, whip: CGFloat = 0, intake: Intake? = nil
    ) -> Drawing {
        let bones = topBones(envelope: envelope)
        let end = envelope.end
        let weight = intake.map { smoothstep(max(end - line.end, 0) / $0.zone) } ?? 0
        // Where the spine's arc `s` (at rest) is drawn now, and how big it is there.
        func placed(_ s: CGFloat) -> (at: CGFloat, scale: CGFloat) {
            var at = line.end - (end - s)
            if at < line.bendEnd {
                at = min(at + reel, line.bendEnd)
            }
            return intake?.place(at, weight: weight) ?? (at, 1)
        }
        // Taken in at the tail: past its tip, or too small to draw. The tip comes in from the line's start with the weight, so
        // a line just shorter than the spine draws it as at rest.
        func isIn(_ place: (at: CGFloat, scale: CGFloat)) -> Bool {
            guard let intake else { return false }
            return place.at < intake.tip * weight || place.scale < 0.02
        }
        // The line's frame where `s` is drawn, at `at`.
        func frame(at: CGFloat, s: CGFloat) -> Frame {
            var f = line.frame(at: at)
            let free = 1 - s / whipLength
            guard whip != 0, free > 0 else { return f }
            let out = whip * free * free
            let turn = -2 * whip * free / whipLength
            let n = f.normal
            let t = CGPoint(x: f.tangent.x + n.x * turn, y: f.tangent.y + n.y * turn)
            let l = hypot(t.x, t.y)
            f.point.x += n.x * out
            f.point.y += n.y * out
            f.tangent = CGPoint(x: t.x / l, y: t.y / l)
            return f
        }
        // What is added to an arc to get its phase: `anchor` at the page top's bottom edge.
        let shift = anchor - end
        var collector = Collector()
        // The construction lines and the fibres on the feed's grid (whole points from the bottom edge), one sample past it.
        for (index, guide) in guides.enumerated() {
            var points: [CGPoint] = []
            var s = end - (end / guideStep).rounded(.down) * guideStep
            while s <= end + guideStep + 0.001 {
                let place = placed(s)
                if !isIn(place) {
                    let across = offset(guide: guide, phase: s + shift) * place.scale
                    points.append(frame(at: place.at, s: s).place(CGPoint(x: across, y: 0)))
                }
                s += guideStep
            }
            collector.add([points], key: index, width: guideWidth, opacity: guide.opacity)
        }
        var lines = [[CGPoint]](repeating: [], count: fibres.count)
        var cursor = 0
        var s = end - end.rounded(.down)
        while s <= end + 1.001 {
            let place = placed(s)
            if !isIn(place) {
                let g = spread(at: s, bones: bones, cursor: &cursor)
                let f = frame(at: place.at, s: s)
                for index in fibres.indices {
                    let across = offset(fibre: index, spread: g, phase: s + shift) * place.scale
                    lines[index].append(f.place(CGPoint(x: across, y: 0)))
                }
            }
            s += 1
        }
        for (index, fibre) in fibres.enumerated() {
            collector.add([lines[index]], key: 10 + index, width: fibre.width, opacity: fibre.opacity)
        }
        // Every bone that starts above the bottom edge's reach (the last one is only there for the fibres).
        for b in bones.dropLast() {
            let place = placed(b.c)
            let shown = weight > 0 ? intake?.shown(at: place.at, scale: place.scale) ?? 1 : 1
            guard shown > 0.01 else { continue }
            let f = frame(at: place.at, s: b.c)
            // One that has left the screen is nothing to draw.
            guard f.point.x > -2 * Envelope.full - reach else { continue }
            let k = place.scale
            collector.add(sketch(b), fade: shown) { points in
                points.map { f.place(CGPoint(x: $0.x * k, y: $0.y * k)) }
            }
        }
        return collector.drawing
    }

    /// The spine taken in by a mark held over its straight stretch down the left edge, once Home has scrolled past the
    /// bend: what `top` draws with an `intake` there, but from the page top's bones and the feed's alike, so it carries on
    /// down the feed. `envelope` is the page top's at rest (its bones; `envelope.end` is the page top's bottom edge, where
    /// the feed's rows take over), and `tip` the arc of the page top's line at rest where the spine is gone (the tail's
    /// tip), past `envelope.end` once the feed is under the mark. Within `zone` under the tip every bone and fibre is
    /// smaller and closer to the next, as `Intake` has them; from there on all is as the page top and the rows draw it, and
    /// the drawing runs a bone past `cut` under the tip, where they take over. In the tip's own coordinates: the tip at
    /// (0, 0), the line straight down +y.
    public static func edge(envelope: Envelope, tip: CGFloat, zone: CGFloat, cut: CGFloat) -> Drawing {
        let end = envelope.end
        let intake = Intake(tip: 0, zone: zone)
        // Arcs (of the line at rest) from where it is too small to draw to a bone past the cut.
        let low = tip + zone * (1 + log(0.02))
        let high = tip + cut + reach
        // The bones there: the page top's while it reaches that far, then the feed's, on from the page top's last.
        var bones: [Bone] = []
        var next = Int(((low - end - reach) / feedPitch).rounded(.down)) - 2
        if low - 2 * pitch(half: Envelope.full) < end {
            let top = topBones(envelope: envelope)
            bones = Array(top.dropLast())
            next = top.last?.index ?? next
        }
        let last = Int(((high - end + reach) / feedPitch).rounded(.up)) + 2
        if next <= last {
            for index in next ... last {
                var b = feedBone(index)
                b.a += end
                b.c += end
                bones.append(b)
            }
        }
        guard !bones.isEmpty else { return Drawing() }
        func placed(_ s: CGFloat) -> (at: CGFloat, scale: CGFloat) {
            intake.place(s - tip, weight: 1)
        }
        // The phase at an arc: `anchor` at the page top's bottom edge, as `top` and `row` count it.
        let shift = anchor - end
        var collector = Collector()
        for (index, guide) in guides.enumerated() {
            var points: [CGPoint] = []
            var s = end + ((low - end) / guideStep).rounded(.down) * guideStep
            while s <= high + guideStep + 0.001 {
                let place = placed(s)
                if place.scale >= 0.02 {
                    points.append(CGPoint(x: offset(guide: guide, phase: s + shift) * place.scale, y: place.at))
                }
                s += guideStep
            }
            collector.add([points], key: index, width: guideWidth, opacity: guide.opacity)
        }
        var lines = [[CGPoint]](repeating: [], count: fibres.count)
        var cursor = 0
        var s = end + (low - end).rounded(.down)
        while s <= high + 1.001 {
            let place = placed(s)
            if place.scale >= 0.02 {
                let g = spread(at: s, bones: bones, cursor: &cursor)
                for index in fibres.indices {
                    let across = offset(fibre: index, spread: g, phase: s + shift) * place.scale
                    lines[index].append(CGPoint(x: across, y: place.at))
                }
            }
            s += 1
        }
        for (index, fibre) in fibres.enumerated() {
            collector.add([lines[index]], key: 10 + index, width: fibre.width, opacity: fibre.opacity)
        }
        for b in bones where b.a + b.p + reach > low && b.a - reach < high {
            let place = placed(b.c)
            let shown = intake.shown(at: place.at, scale: place.scale)
            guard shown > 0.01 else { continue }
            let k = place.scale
            collector.add(sketch(b), fade: shown) { points in
                points.map { CGPoint(x: $0.x * k, y: place.at + $0.y * k) }
            }
        }
        return collector.drawing
    }

    /// The spine down the feed's left edge, at `x`, through one row: `top` is the row's top (points under the page top's
    /// bottom edge) and `height` its height, and the drawing is in the row's own coordinates. `ends`: the feed ends with
    /// this row, so the spine does too, on a whole bone at least `endRoom` before the row's end, the fibres and the
    /// construction lines gathering for `endRoom` after it.
    public static func row(top: CGFloat, height: CGFloat, x: CGFloat, ends: Bool = false) -> Drawing {
        let bottom = top + height
        let first = Int(((top - reach) / feedPitch).rounded(.down)) - 2
        let last = Int(((bottom + reach) / feedPitch).rounded(.up)) + 2
        var bones: [Bone] = []
        for index in first ... last {
            let b = feedBone(index)
            if ends, b.a + b.p > bottom - endRoom { break }
            bones.append(b)
        }
        var collector = Collector()
        guard let lastBone = bones.last else { return collector.drawing }
        // Where the lines stop: a sample past the row's end, or, at the feed's end, just after the last bone.
        let end = ends ? min(bottom, lastBone.a + lastBone.p + endRoom) : .infinity
        for (index, guide) in guides.enumerated() {
            var points: [CGPoint] = []
            var y = ((top - guideStep) / guideStep).rounded(.down) * guideStep
            let stop = min(bottom + guideStep, end)
            while y <= stop + 0.001 {
                points.append(CGPoint(x: x + offset(guide: guide, phase: anchor + y), y: y - top))
                y += guideStep
            }
            collector.add([points], key: index, width: guideWidth, opacity: guide.opacity)
        }
        var lines = [[CGPoint]](repeating: [], count: fibres.count)
        var cursor = 0
        var y = top.rounded(.down) - 1
        let stop = min(bottom.rounded(.up) + 1, end)
        while y <= stop + 0.001 {
            let g = spread(at: y, bones: bones, cursor: &cursor)
            for index in fibres.indices {
                lines[index].append(CGPoint(x: x + offset(fibre: index, spread: g, phase: anchor + y), y: y - top))
            }
            y += 1
        }
        for (index, fibre) in fibres.enumerated() {
            collector.add([lines[index]], key: 10 + index, width: fibre.width, opacity: fibre.opacity)
        }
        for b in bones where b.a - reach < bottom && b.a + b.p + reach > top {
            collector.add(sketch(b)) { points in
                points.map { CGPoint(x: x + $0.x, y: b.c - top + $0.y) }
            }
        }
        return collector.drawing
    }

    // MARK: Pure parts

    /// Cosine-eased keyframes: `value` between the keys' own, held at the first and the last.
    static func keyframes(_ value: CGFloat, _ keys: [(at: CGFloat, value: CGFloat)]) -> CGFloat {
        guard let first = keys.first, let last = keys.last else { return 0 }
        if value <= first.at { return first.value }
        for index in 1 ..< keys.count where value <= keys[index].at {
            let a = keys[index - 1]
            let b = keys[index]
            let t = (value - a.at) / max(b.at - a.at, 1e-6)
            return a.value + (b.value - a.value) * (0.5 - 0.5 * cos(.pi * t))
        }
        return last.value
    }

    /// The smaller of `a` and `b`, with the place where they trade over rounded off across `k` (a polynomial smooth minimum).
    static func smoothMin(_ a: CGFloat, _ b: CGFloat, _ k: CGFloat) -> CGFloat {
        let h = max(k - abs(a - b), 0) / k
        return min(a, b) - h * h * k / 4
    }

    static func smoothstep(_ t: CGFloat) -> CGFloat {
        let c = min(max(t, 0), 1)
        return c * c * (3 - 2 * c)
    }

    static func clamp(_ value: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        min(max(value, low), high)
    }
}
