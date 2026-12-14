import Foundation

/// How his line is spoken: a lively steady pace, a short breath after punctuation, and a count of the words that have
/// just begun, for the soft ticks under them. Plain values, so the pace is worked out without a screen.
struct GuideSpeech: Equatable {
    /// Characters a second.
    static let pace: Double = 46
    /// The breath after a comma, and after the end of a sentence.
    static let shortBreath: TimeInterval = 0.10
    static let longBreath: TimeInterval = 0.26

    private(set) var characters: [Character]
    /// How far he has got, in characters: whole characters are said, the fraction is the next one coming in.
    private(set) var position: Double = 0
    /// What he still waits before the next character.
    private var breath: TimeInterval = 0
    /// Where he stops and waits for a tap, when a long line pages; nil is no stop.
    var stop: Int?

    init(text: String = "", stop: Int? = nil) {
        characters = Array(text)
        self.stop = stop
    }

    /// The characters he has said so far, whole ones.
    var said: Int { min(Int(position), limit) }

    /// How far he can go now: the end of what has come in, or the stop.
    var limit: Int { min(stop ?? characters.count, characters.count) }

    /// He has said everything he can for now.
    var isAtLimit: Bool { position >= Double(limit) }

    /// He has said the whole line, and no more of it is coming in or waiting behind a stop.
    var isDone: Bool { position >= Double(characters.count) }

    /// More of the line has come in; he goes on from where he was.
    mutating func append(_ more: String) {
        characters.append(contentsOf: more)
    }

    /// The whole line as the server has it, which wins over the pieces: he keeps his place in it.
    mutating func replace(with text: String) {
        characters = Array(text)
        position = min(position, Double(characters.count))
    }

    /// A tap: everything he can say now is said at once.
    mutating func finishNow() {
        position = Double(limit)
        breath = 0
    }

    /// Goes back to the start of the line, for a line that is said again from the top.
    mutating func restart() {
        position = 0
        breath = 0
    }

    /// Moves `seconds` on. Returns how many words began in that time.
    @discardableResult
    mutating func advance(_ seconds: TimeInterval) -> Int {
        var remaining = seconds
        var began = 0
        while remaining > 0, position < Double(limit) {
            if breath > 0 {
                let waited = min(breath, remaining)
                breath -= waited
                remaining -= waited
                continue
            }
            let index = Int(position)
            let untilNext = (Double(index + 1) - position) / Self.pace
            guard untilNext <= remaining else {
                position += remaining * Self.pace
                break
            }
            remaining -= untilNext
            position = Double(index + 1)
            if beginsWord(at: index) { began += 1 }
            breath = breath(after: index)
        }
        return began
    }

    private func beginsWord(at index: Int) -> Bool {
        guard !characters[index].isWhitespace else { return false }
        return index == 0 || characters[index - 1].isWhitespace
    }

    /// How long he waits once `index` is said: a breath at a comma, a longer one at the end of a sentence, none at the
    /// end of the line (nothing follows it), and none inside "4.5" or "S2 E4".
    private func breath(after index: Int) -> TimeInterval {
        guard index + 1 < characters.count else { return 0 }
        let next = characters[index + 1]
        switch characters[index] {
        case "," where next.isWhitespace, ";" where next.isWhitespace, ":" where next.isWhitespace:
            return Self.shortBreath
        case "." where next.isWhitespace, "!" where next.isWhitespace, "?" where next.isWhitespace, "…":
            return Self.longBreath
        case "—", "–":
            return Self.shortBreath
        default:
            return 0
        }
    }
}
