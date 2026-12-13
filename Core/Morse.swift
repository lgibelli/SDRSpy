import Accelerate
import Foundation

/// Reads Morse code from sound. Works on a stretch of audio at once, which lets it measure the
/// sender's speed first, and says nothing at all when the sound doesn't look like Morse.
enum Morse {
    struct Reading: Equatable {
        var text: String
        var speed: Int            // words a minute
        /// Words with a pause on both sides, so certainly not cut off.
        var whole: [String]
    }

    static let alphabet: [String: Character] = {
        var t: [String: Character] = [:]
        for part in """
        A.- B-... C-.-. D-.. E. F..-. G--. H.... I.. J.--- K-.- L.-.. M-- N-. O--- P.--. Q--.- R.-. S... T- U..- V...- W.-- X-..- Y-.-- Z--.. \
        0----- 1.---- 2..--- 3...-- 4....- 5..... 6-.... 7--... 8---.. 9----. /-..-. ?..--.. =-...- +.-.-.
        """.split(separator: " ") { t[String(part.dropFirst())] = part.first! }
        t[".-.-.-"] = "."; t["--..--"] = ","; t["-....-"] = "-"
        return t
    }()

    /// `audio` at 24 kHz. `tones` is where the tone can be.
    static func read(_ audio: [Float], tones: ClosedRange<Double>) -> Reading? {
        let rate = 24_000.0, n = audio.count / 2_400 * 2_400
        guard n >= Int(rate * 2) else { return nil }
        let x = Array(audio[..<n])

        let power = Spectrum(4096).power(IQ(re: x, im: [Float](repeating: 0, count: n)))
        let bin = rate / 4096, at = { (hz: Double) in 2048 + Int((hz / bin).rounded()) }
        let range = at(tones.lowerBound)...at(tones.upperBound)
        guard let top = range.max(by: { power[$0] < power[$1] }) else { return nil }

        // Follow the tone's strength, 500 times a second.
        let z = Mixer(shift: Double(top - 2048) * bin, rate: rate)(IQ(re: x, im: [Float](repeating: 0, count: n)))
        func slow(_ v: [Float]) -> [Float] {
            FIR(lowpass(cutoff: 45, rate: 1_000, taps: 61), by: 2)(FIR(lowpass(cutoff: 250, rate: rate, taps: 241), by: 24)(v))
        }
        let re = slow(z.re), im = slow(z.im)
        let level = zip(re, im).map { ($0 * $0 + $1 * $1).squareRoot() }.dropFirst(40)
        let sorted = level.sorted()
        let quiet = sorted[sorted.count / 4], loud = sorted[sorted.count * 98 / 100]
        guard loud > quiet * 3.5 else { return nil }       // a steady tone or plain noise

        // Short-wave signals fade, so judge each moment against its surroundings.
        let e = Array(level), reach = 400
        var blockTop: [Float] = stride(from: 0, to: e.count, by: 100).map { e[$0..<min(e.count, $0 + 100)].max()! }
        let tops = blockTop
        for i in tops.indices { blockTop[i] = tops[max(0, i - reach / 100)...min(tops.count - 1, i + reach / 100)].max()! }
        var runs: [(on: Bool, ms: Double)] = []
        for (i, v) in e.enumerated() {
            let on = v > max(0.45 * blockTop[i / 100], 0.3 * loud)
            if runs.last?.on == on { runs[runs.count - 1].ms += 2 } else { runs.append((on, 2)) }
        }
        // Drop clicks and dropouts too short for any operator.
        var clean: [(on: Bool, ms: Double)] = []
        for r in runs {
            if let l = clean.last, l.on == r.on || r.ms < 12 { clean[clean.count - 1].ms += r.ms } else { clean.append(r) }
        }
        if clean.first?.on == false { clean.removeFirst() } else if !clean.isEmpty { clean.removeFirst(min(2, clean.count)) }   // cut off by the start
        if clean.last?.on == true { clean.removeLast() }
        let marks = clean.filter(\.on).map(\.ms).sorted()
        guard marks.count >= 5 else { return nil }

        // Two lengths of mark, one about three times the other.
        let low = marks[marks.count / 10], high = marks[marks.count * 9 / 10]
        guard high > low * 1.8 else { return nil }
        let border = (low * high).squareRoot()
        let short = marks.filter { $0 < border }, long = marks.filter { $0 >= border }
        let dot = short[short.count / 2], dash = long[long.count / 2]
        guard (2.1...4.6).contains(dash / dot), (20...260).contains(dot) else { return nil }
        let fits = marks.filter { abs($0 - dot) < dot * 0.4 || abs($0 - dash) < dash * 0.3 }.count
        guard Double(fits) >= Double(marks.count) * 0.85 else { return nil }
        let unit = (dot + dash / 3) / 2
        let inner = clean.filter { !$0.on && $0.ms < 2 * unit }.map(\.ms)
        guard !inner.isEmpty, Double(inner.filter { abs($0 - unit) < unit * 0.5 }.count) >= Double(inner.count) * 0.75 else { return nil }

        var words: [(text: String, whole: Bool)] = [], word = "", sign = "", started = false
        func endSign() { if !sign.isEmpty { word.append(alphabet[sign] ?? "\u{FFFD}"); sign = "" } }
        for r in clean {
            if r.on { sign.append(r.ms < border ? "." : "-"); continue }
            if r.ms >= 2 * unit { endSign() }
            if r.ms >= 5 * unit { if !word.isEmpty { words.append((word, started)) }; word = ""; started = true }
        }
        endSign()
        if !word.isEmpty { words.append((word, false)) }
        let text = words.map(\.text).joined(separator: " "), letters = text.filter { $0 != " " }
        let unknown = letters.filter { $0 == "\u{FFFD}" }.count
        // Noise mostly turns into E and T.
        let simple = letters.filter { $0 == "E" || $0 == "T" }.count
        guard letters.count >= 2, unknown * 8 <= letters.count, simple * 2 <= letters.count else { return nil }
        return Reading(text: text.replacingOccurrences(of: "\u{FFFD}", with: "·"), speed: Int((1_200 / unit).rounded()),
                       whole: words.filter { $0.whole && !$0.text.contains("\u{FFFD}") }.map(\.text))
    }

    /// On and off times of a message in units of one dot, for the demo and the tests.
    static func keying(_ text: String) -> [Bool] {
        let signs = Dictionary(uniqueKeysWithValues: alphabet.map { ($0.value, $0.key) })
        var out: [Bool] = []
        for c in text.uppercased() {
            guard let s = signs[c] else { out += [Bool](repeating: false, count: 4); continue }
            for m in s { out += [Bool](repeating: true, count: m == "." ? 1 : 3) + [false] }
            out += [false, false]
        }
        return out
    }
}
