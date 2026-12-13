import Foundation

/// Reads the Radio Data System that FM stations send along with their sound (IEC 62106):
/// 1187.5 bits a second on a suppressed carrier at 57 kHz.
final class RDS {
    private(set) var name: String?
    private(set) var text: String?
    /// The number that identifies a programme, the same on all of its transmitters.
    private(set) var programme: UInt16?
    /// Every name seen since the last call, with how often.
    func takeNames() -> [String: Int] { defer { fresh = [:] }; return fresh }
    private var fresh: [String: Int] = [:]
    /// Groups received with the parts that matter intact.
    private(set) var groups = 0

    static let bitRate = 1_187.5
    static let input = 192_000.0
    private static let rate = 24_000.0, bins = 20

    private let down = Mixer(shift: 57_000, rate: RDS.input)
    private let filter = (FIR(lowpass(cutoff: 2_600, rate: RDS.input, taps: 321), by: 8), FIR(lowpass(cutoff: 2_600, rate: RDS.input, taps: 321), by: 8))

    // MARK: Samples to bits

    /// One bit is one cycle of a sine, so that is also the filter that fits it best.
    private static let shape: [Float] = (0..<20).map { Float(sin(2 * Double.pi * (Double($0) + 0.5) / (rate / bitRate))) }
    private var tail = IQ(re: [Float](repeating: 0, count: 19), im: [Float](repeating: 0, count: 19))
    private var phase = 0.0, sinceBit = 0
    private var energy = [Float](repeating: 0, count: bins), best = 0
    private var last: (re: Float, im: Float) = (0, 0)

    /// `multiplex` is the FM discriminator's output at 192 kHz.
    func process(_ multiplex: [Float]) {
        let z = down(IQ(re: multiplex, im: [Float](repeating: 0, count: multiplex.count)))
        tail.re += filter.0(z.re); tail.im += filter.1(z.im)
        let n = tail.count - 19
        for i in 0..<n {
            var re: Float = 0, im: Float = 0
            for k in 0..<20 { re += tail.re[i + k] * Self.shape[k]; im += tail.im[i + k] * Self.shape[k] }
            phase += Self.bitRate / Self.rate
            if phase >= 1 { phase -= 1 }
            sinceBit += 1
            // The moment in the bit at which the filter fits best is where its output is strongest on average.
            let bin = min(Self.bins - 1, Int(phase * Double(Self.bins)))
            energy[bin] += 0.02 * (re * re + im * im - energy[bin])
            guard bin == best, sinceBit > 12 else { continue }
            sinceBit = 0
            // Each bit says whether the phase turned over since the one before, so the carrier's own phase doesn't matter.
            receive(re * last.re + im * last.im < 0 ? 1 : 0)
            last = (re, im)
            let top = energy.indices.max { energy[$0] < energy[$1] }!
            if energy[top] > 1.15 * energy[best] { best = top }
        }
        tail.re.removeFirst(n); tail.im.removeFirst(n)
    }

    // MARK: Bits to blocks

    /// What is added to the checkword of blocks A, B, C, D, and of C in version B groups.
    static let offsets: [UInt32] = [0x0FC, 0x198, 0x168, 0x1B4, 0x350]

    static func checkword(_ data: UInt32) -> UInt32 {
        var r = data << 10
        for bit in stride(from: 25, through: 10, by: -1) where r & (1 << bit) != 0 { r ^= 0x5B9 << (bit - 10) }
        return r & 0x3FF
    }

    private var register: UInt32 = 0, count = 0
    private var synced = false, expected = 0, bitsLeft = 0, failures = 0
    private var sighting: (at: Int, block: Int)?
    private var blocks = [UInt16?](repeating: nil, count: 4)

    private func receive(_ bit: UInt32) {
        register = (register << 1 | bit) & 0x3FF_FFFF
        count += 1
        let data = register >> 10, offset = Self.checkword(data) ^ (register & 0x3FF)
        guard synced else {
            guard count >= 26, let k = Self.offsets.firstIndex(of: offset) else { return }
            let block = k == 4 ? 2 : k
            if let s = sighting, (count - s.at) % 26 == 0, count - s.at <= 26 * 6, (s.block + (count - s.at) / 26) % 4 == block {
                synced = true; failures = 0; expected = block; blocks = [nil, nil, nil, nil]
                accept(UInt16(data), ok: true)
            }
            sighting = (count, block)
            return
        }
        bitsLeft -= 1
        if bitsLeft == 0 { accept(UInt16(data), ok: offset == Self.offsets[expected] || expected == 2 && offset == Self.offsets[4]) }
    }

    private func accept(_ data: UInt16, ok: Bool) {
        blocks[expected] = ok ? data : nil
        failures = ok ? max(0, failures - 1) : failures + 1
        if failures > 12 { synced = false; sighting = nil; return }
        if expected == 3 { group(); blocks = [nil, nil, nil, nil] }
        expected = (expected + 1) % 4
        bitsLeft = 26
    }

    // MARK: Blocks to words

    private var programmes: [UInt16: Int] = [:]
    private var spelling: [UInt8] = [], names: [[UInt8]: Int] = [:]
    private var message = [Int: [UInt8]](), messageFlag: UInt16 = 2

    private func group() {
        if let a = blocks[0] {
            programmes[a, default: 0] += 1
            programme = programmes.filter { $0.value >= 3 }.max { $0.value < $1.value }?.key
        }
        guard let b = blocks[1] else { return }
        groups += 1
        let kind = b >> 12, versionB = b & 0x800 != 0
        func pair(_ x: UInt16) -> [UInt8] { [UInt8(x >> 8), UInt8(x & 255)] }
        if kind == 0, let d = blocks[3] {
            // The name comes in four pieces. Only pieces received in order are put together, and
            // only a spelling seen twice counts, because some stations keep changing it.
            let segment = Int(b & 3)
            if segment == 0 { spelling = [] }
            guard spelling.count == segment * 2 else { spelling = []; return }
            spelling += pair(d)
            if spelling.count == 8 {
                names[spelling, default: 0] += 1
                if let n = Self.string(spelling) { fresh[n, default: 0] += 1 }
                if let (bytes, times) = names.max(by: { $0.value < $1.value }), times >= 2 { name = Self.string(bytes) }
            }
        } else if kind == 2 {
            if b & 0x10 != messageFlag { messageFlag = b & 0x10; message = [:] }   // a new message begins
            let segment = Int(b & 15)
            if versionB { if let d = blocks[3] { message[segment] = pair(d) } }
            else if let c = blocks[2], let d = blocks[3] { message[segment] = pair(c) + pair(d) }
            var all: [UInt8] = []
            for k in 0..<16 {
                guard let part = message[k] else { return }
                all += part
                if let end = all.firstIndex(of: 0x0D) { all = Array(all[..<end]); break }
            }
            text = Self.string(all)
        }
    }

    /// The character set of RDS: ASCII, with its own upper half.
    private static let upper = Array("áàéèíìóòúùÑÇŞβ¡Ĳâäêëîïôöûüñçşǧıĳªα©‰Ǧěňőπ€£$←↑→↓º¹²³±İńűµ¿÷°¼½¾§ÁÀÉÈÍÌÓÒÚÙŘČŠŽÐĿÂÄÊËÎÏÔÖÛÜřčšžđŀÃÅÆŒŷÝÕØÞŊŔĆŚŹŦðãåæœŵýõøþŋŕćśźŧ")
    private static func string(_ bytes: [UInt8]) -> String? {
        let s = String(bytes.map { b -> Character in
            b >= 0x80 ? (Int(b) - 0x80 < upper.count ? upper[Int(b) - 0x80] : " ") : b >= 0x20 && b < 0x7F ? Character(UnicodeScalar(b)) : " "
        }).split(separator: " ").joined(separator: " ")
        return s.isEmpty ? nil : s
    }

    // MARK: Sending, for the demo and the tests

    /// The bits of a station that sends `name` (8 characters) and `text` over and over, ready to modulate.
    static func transmission(programme: UInt16, name: String, text: String) -> [UInt8] {
        let n = Array(name.padding(toLength: 8, withPad: " ", startingAt: 0).utf8), t = Array((text + "\r").utf8)
        let message = t + [UInt8](repeating: 0x20, count: (4 - t.count % 4) % 4)
        var groups: [[UInt16]] = []
        func word(_ a: UInt8, _ b: UInt8) -> UInt16 { UInt16(a) << 8 | UInt16(b) }
        for k in 0..<max(4, message.count / 4) {
            let s = k % 4, m = k % (message.count / 4) * 4
            groups.append([programme, UInt16(s), 0xE0CD, word(n[s * 2], n[s * 2 + 1])])
            groups.append([programme, 0x2000 | UInt16(m / 4), word(message[m], message[m + 1]), word(message[m + 2], message[m + 3])])
        }
        // Names need all four pieces in a row, so finish the last round.
        while groups.count % 8 != 0 { let s = groups.count / 2 % 4; groups += [[programme, UInt16(s), 0xE0CD, word(n[s * 2], n[s * 2 + 1])], groups[1]] }
        var bits: [UInt8] = []
        for g in groups { for (i, d) in g.enumerated() {
            let w = UInt32(d) << 10 | (checkword(UInt32(d)) ^ offsets[i])
            for k in stride(from: 25, through: 0, by: -1) { bits.append(UInt8(w >> UInt32(k) & 1)) }
        } }
        // Differential coding; repeated once so that the pattern also joins up with itself.
        var out: [UInt8] = [], state: UInt8 = 0
        for b in bits + bits { state ^= b; out.append(state) }
        return out
    }
}
