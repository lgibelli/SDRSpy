import Foundation

/// Drives the receiver: sweeps everything it can hear, goes back to record what it found,
/// and drops all that the moment the user wants to listen to something.
final class Scanner {
    enum Activity: Equatable {
        case sweeping(Double), recording(Double, Int), listening(Double), sensors, paused, stopped(String)
    }
    struct Callbacks {
        var activity: (Activity, _ firstSweep: Double?) -> Void = { _, _ in }
        var signals: ([Signal]) -> Void = { _ in }
        var strip: (_ centre: Double, _ spectrum: [Float], _ floor: Float) -> Void = { _, _, _ in }
        var waterfall: (_ centre: Double, _ spectrum: [Float], _ floor: Float) -> Void = { _, _, _ in }
        var audio: ([Float]) -> Void = { _ in }
        var level: (_ snr: Float, _ open: Bool) -> Void = { _, _ in }
        var burst: (Burst) -> Void = { _ in }
    }

    static let step = 2 * Detector.usable
    static let windows: [Double] = Array(stride(from: 360_000, to: 31_000_000, by: step)).filter { $0 + 300_000 <= 31_000_000 }
        + Array(stride(from: 60_300_000, to: 260_000_000, by: step)).filter { $0 + 300_000 <= 260_000_000 }

    private let source: RadioSource
    private let loops: LoopStore
    private let callbacks: Callbacks
    private let fft = Spectrum()
    private let lock = NSLock()
    private var target: (hz: Double, mode: Mode)?
    private var targetChanged = false
    private var isPaused = false, isStopped = false, wantsSensors = false, converted: Double?

    private var signals: [String: Signal] = [:]
    private var floors: [Double: Float] = [:]
    private var next = 0, swept = 0
    private var visited: [Double: Date] = [:]
    /// Loops come back from another queue and are merged in by the scanner's own thread.
    private var finished: [(String, Signal.Loop)] = []

    init(source: RadioSource, loops: LoopStore, known: [Signal] = [], callbacks: Callbacks) {
        self.source = source
        self.loops = loops
        self.callbacks = callbacks
        for s in known { signals[s.id] = s }
    }

    func start() {
        let t = Thread { [self] in run(); source.close() }
        t.qualityOfService = .userInitiated
        t.stackSize = 4 << 20
        t.start()
    }
    func listen(_ hz: Double, _ mode: Mode) { lock.withLock { target = (hz, mode); wantsSensors = false; targetChanged = true } }
    func stopListening() { lock.withLock { target = nil; targetChanged = true } }
    /// Stay where the sensors are until told otherwise.
    func listenForSensors(_ on: Bool, converted hz: Double? = nil) {
        lock.withLock { wantsSensors = on; converted = hz; if on { target = nil }; targetChanged = true }
    }
    func pause(_ on: Bool) { lock.withLock { isPaused = on } }
    func stop() { lock.withLock { isStopped = true } }

    private var interrupted: Bool { lock.withLock { isStopped || isPaused || wantsSensors || target != nil } }

    private func run() {
        var sincePublish = Date.distantPast
        while true {
            let (stopped, paused, wanted, sensors) = lock.withLock { (isStopped, isPaused, target, wantsSensors) }
            if stopped { return }
            mergeFinishedLoops()
            if Date().timeIntervalSince(sincePublish) > 0.4 { publish(); sincePublish = Date() }
            var ok = true
            if let wanted {
                ok = live(wanted.hz, wanted.mode)
            } else if sensors {
                ok = watchSensors()
            } else if paused {
                callbacks.activity(.paused, nil)
                ok = source.read() != nil
            } else if swept < Self.windows.count {
                ok = sweepNext()          // the first pass over everything comes before any recording
            } else {
                // Then alternate: record one busy window, look again at a few others.
                ok = recordNext()
                for _ in 0..<24 where ok && !interrupted { ok = sweepNext() }
            }
            if !ok {
                publish()
                callbacks.activity(.stopped("The receiver stopped sending data. Unplug it, plug it in again and press Start."), nil)
                return
            }
        }
    }

    // MARK: Sweep

    private func sweepNext() -> Bool {
        let centre = Self.windows[next]
        next = (next + 1) % Self.windows.count
        callbacks.activity(.sweeping(centre), swept < Self.windows.count ? Double(swept) / Double(Self.windows.count) : nil)
        source.tune(centre)
        guard let x = collect(blocks: 20) else { return false }   // 0.2 s
        examine(fft.power(x), at: centre)
        swept = min(swept + 1, Self.windows.count)
        return true
    }

    private func collect(blocks: Int) -> IQ? {
        var all = IQ()
        for _ in 0..<blocks {
            guard let x = source.read() else { return nil }
            all.re += x.re; all.im += x.im
        }
        return all
    }

    private func examine(_ spectrum: [Float], at centre: Double) {
        let here = Detector(spectrum: spectrum, centre: centre, knownFloor: floors[centre])
        // Let the remembered noise floor rise slowly, so one lucky quiet moment doesn't stick.
        floors[centre] = min(here.floor * 1.1, Detector.quietLevel(spectrum))
        for d in here.find() { note(d) }
        callbacks.strip(centre, spectrum, here.floor)
    }

    private func note(_ d: Detection) {
        let now = Date()
        if let old = signals.values.filter({ $0.band == d.band && abs($0.hz - d.hz) <= d.tolerance }).min(by: { abs($0.hz - d.hz) < abs($1.hz - d.hz) }) {
            var s = old
            s.snr = d.snr; s.lastSeen = now; s.times += 1
            s.bare = old.bare && d.bare   // modulation heard once is enough
            if s.station == nil, !s.bare || old.bare == d.bare { s.category = d.category; s.name = d.name; s.mode = d.mode }
            signals[s.id] = s
        } else {
            let id = "\(Int((d.hz / 100).rounded()))-\(d.mode.rawValue)"
            signals[id] = Signal(id: id, hz: d.hz, mode: d.mode, name: d.name, band: d.band, category: d.category,
                                 snr: d.snr, firstSeen: now, lastSeen: now, bare: d.bare)
        }
    }

    private func publish() { callbacks.signals(Array(signals.values)) }

    private func mergeFinishedLoops() {
        for (id, loop) in lock.withLock({ defer { finished = [] }; return finished }) { signals[id]?.loop = loop }
    }

    private func learn(_ tap: LoopTap) {
        let (station, text) = tap.decoded()
        if let rds = tap.rds { signals[tap.signal.id]?.heard(names: rds.takeNames()) }
        else if let station { signals[tap.signal.id]?.station = station; signals[tap.signal.id]?.category = .beacon }
        if let text { signals[tap.signal.id]?.text = text }
    }

    private func save(_ tap: LoopTap) {
        learn(tap)
        let id = tap.signal.id, when = Date()
        loops.append(tap.take(), to: id) { [self] seconds in
            lock.withLock { finished.append((id, .init(recorded: when, seconds: seconds))) }
        }
    }

    // MARK: Recording visits

    private func worthRecording(_ s: Signal) -> Bool { s.playable && !s.bare && Date().timeIntervalSince(s.lastSeen) < 1_800 }

    /// Goes to the window, among those with something to hear, that has waited longest.
    private func recordNext() -> Bool {
        let busy = Dictionary(grouping: signals.values.filter(worthRecording)) { s in
            Self.windows.min { abs($0 - s.hz) < abs($1 - s.hz) }!
        }
        // Among places not recorded yet, start where there is most to enjoy.
        func appeal(_ c: Double) -> Int { busy[c]!.reduce(0) { $0 + ($1.category == .other || $1.category == .beacon ? 1 : $1.mode == .wfm ? 12 : 3) } }
        guard let centre = busy.keys.min(by: {
            let a = visited[$0] ?? .distantPast, b = visited[$1] ?? .distantPast
            return a == b ? appeal($0) > appeal($1) : a < b
        }) else { return true }
        visited[centre] = Date()
        let chosen = busy[centre]!.sorted { $0.loop?.recorded ?? .distantPast < $1.loop?.recorded ?? .distantPast }.prefix(12)
        let taps = chosen.map { LoopTap($0, centre: centre) }
        callbacks.activity(.recording(centre, taps.count), nil)
        source.tune(centre)
        guard let x = collect(blocks: 10) else { return false }
        let spectrum = fft.power(x)
        examine(spectrum, at: centre)
        let noise = noisePerHertz(Detector.quietLevel(spectrum), centre)
        for _ in 0..<1_200 {   // 12 s
            if interrupted { break }
            guard let x = source.read() else { return false }
            DispatchQueue.concurrentPerform(iterations: taps.count) { _ = taps[$0].process(x, noise: noise) }
        }
        taps.forEach(save)
        return true
    }

    private func noisePerHertz(_ bin: Float, _ centre: Double) -> Float {
        min(bin, floors[centre] ?? bin) / Spectrum.noiseBandwidth / Float(fft.binWidth)
    }

    // MARK: Sensors

    private func watchSensors() -> Bool {
        let hz = lock.withLock { targetChanged = false; return converted }
        guard source.tuneToSensors(converted: hz) else { lock.withLock { wantsSensors = false }; return true }
        callbacks.activity(.sensors, nil)
        let catcher = PulseCatcher()
        while !lock.withLock({ targetChanged || isStopped }) {
            guard let x = source.read() else { return false }
            for b in catcher.process(x) { callbacks.burst(b) }
        }
        return true
    }

    // MARK: Live listening

    private func live(_ hz: Double, _ mode: Mode) -> Bool {
        lock.withLock { targetChanged = false }
        // Keep the signal away from the centre, where receivers of this kind have a small blemish.
        var centre = hz + 100_000
        if !AirspySource.covers(centre + 300_000) { centre = hz - 100_000 }
        callbacks.activity(.listening(hz), nil)
        source.tune(centre)
        guard let first = collect(blocks: 10) else { return false }
        var spectrum = fft.power(first)
        examine(spectrum, at: centre)
        publish()
        var noise = noisePerHertz(Detector.quietLevel(spectrum), centre)

        let near = signals.values.filter { worthRecording($0) && abs($0.hz - centre) < 290_000 }
        let known = near.first { $0.mode == mode && abs($0.hz - hz) < 300 }
        let me = LoopTap(known ?? Signal(id: "manual", hz: hz, mode: mode, name: "", band: "", category: .other, snr: 0, firstSeen: Date(), lastSeen: Date()), centre: centre)
        let others = near.filter { $0.id != known?.id }.prefix(11).map { LoopTap($0, centre: centre) }
        let taps = [me] + others
        var recent = IQ(), sinceSave = 0, tick = 0
        defer { for t in taps where t.signal.id != "manual" { save(t) } }

        while true {
            if lock.withLock({ targetChanged || isStopped }) { return true }
            guard let x = source.read() else { return false }
            var heard: [Float] = []
            DispatchQueue.concurrentPerform(iterations: taps.count) { i in
                let y = taps[i].process(x, noise: noise)
                if i == 0 { heard = y }
            }
            if mode == .nfm || mode == .am, !me.open { heard = [Float](repeating: 0, count: heard.count) }
            callbacks.audio(heard)

            recent.re += x.re; recent.im += x.im
            tick += 1
            if tick % 7 == 0 {   // about 14 waterfall lines a second
                spectrum = fft.power(recent)
                recent = IQ()
                let quiet = Detector.quietLevel(spectrum)
                noise = noise * 0.9 + noisePerHertz(quiet, centre) * 0.1
                callbacks.waterfall(centre, spectrum, quiet)
                let expected = noise * Float(mode == .wfm ? 190_000 : mode.width)
                callbacks.level(dB(me.demodulator.power / max(expected, 1e-20)), me.open)
            }
            sinceSave += 1
            if sinceSave % 200 == 0 { learn(me); publish() }
            if sinceSave >= 1_000 {   // every 10 s, so "the last minute" really is
                sinceSave = 0
                for t in taps where t.signal.id != "manual" && t.seconds > 1 { save(t) }
                mergeFinishedLoops()
                publish()
            }
        }
    }
}
