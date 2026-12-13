import SwiftUI

@MainActor @Observable
final class AppModel {
    enum Playing: Equatable { case live, loop }
    enum Page: Hashable { case signals(Category?), sensors }
    enum Sort: String, CaseIterable { case strength = "Strength", frequency = "Frequency", recent = "Last heard" }

    private(set) var signals: [Signal] = []
    private(set) var activity: Scanner.Activity = .stopped("")
    private(set) var firstSweep: Double?
    private(set) var isDemo = false
    private(set) var running = false
    private(set) var hf = Strip(range: 0...31e6)
    private(set) var vhf = Strip(range: 60e6...260e6)
    private(set) var waterfall = Waterfall()
    private(set) var level: (snr: Float, open: Bool) = (0, false)

    private(set) var current: Signal?
    private(set) var playing: Playing?

    var page: Page? = .signals(nil) {
        didSet { if oldValue == .sensors, page != .sensors { stopSensors() } }
    }
    var category: Category? { if case .signals(let c) = page { c } else { nil } }

    private(set) var sensors: [Sensor] = []
    private(set) var strangers: [Stranger] = []
    /// Where a converter between antenna and receiver puts 433.92 MHz, in MHz.
    var converted = UserDefaults.standard.double(forKey: "converted") { didSet { UserDefaults.standard.set(converted, forKey: "converted") } }
    var query = ""
    var sort = Sort.strength
    var volume = UserDefaults.standard.object(forKey: "volume") == nil ? 0.8 : UserDefaults.standard.float(forKey: "volume") {
        didSet { speaker.volume = volume; UserDefaults.standard.set(volume, forKey: "volume") }
    }

    private let speaker = Speaker()
    private var scanner: Scanner?
    private var session = 0
    private var lastSave = Date()
    private let home = URL.applicationSupportDirectory.appending(path: "BandAtlas")
    private var loops: LoopStore
    private var savedSignals: URL { home.appending(path: "signals.json") }

    init() {
        loops = LoopStore(folder: home.appending(path: "Loops"))
        speaker.volume = volume
        if CommandLine.arguments.contains("--demo") { start(demo: true) } else { start() }
        watchForReceiver()
        #if DEBUG
        DebugSnapshot.startIfAsked()
        #endif
    }

    // MARK: Receiver

    func start(demo: Bool = false) {
        stop()
        stoppedByUser = false
        let source: RadioSource
        do { source = demo ? DemoSource() : try AirspySource() } catch {
            activity = .stopped(error.localizedDescription)
            return
        }
        isDemo = demo
        loops = LoopStore(folder: demo ? URL.temporaryDirectory.appending(path: "DemoLoops") : home.appending(path: "Loops"))
        signals = demo ? [] : ((try? JSONDecoder().decode([Signal].self, from: Data(contentsOf: savedSignals))) ?? [])
            .filter { Date().timeIntervalSince($0.lastSeen) < 7 * 86_400 }
        loops.removeAll(except: Set(signals.map(\.id)))
        hf.clear(); vhf.clear()
        sensors = []; strangers = []
        session += 1
        let id = session, speaker = speaker
        // Everything from the scanner's thread is handed to the main thread, and ignored once a newer session began.
        func main(_ work: @escaping @MainActor () -> Void) { DispatchQueue.main.async { if id == self.session { work() } } }
        scanner = Scanner(source: source, loops: loops, known: signals, callbacks: .init(
            activity: { a, p in main { self.activity = a; self.firstSweep = p; if case .stopped = a { self.ended() } } },
            signals: { s in main { self.received(s) } },
            strip: { c, s, f in
                let levels = s.map { dB($0 / f) }
                main { self.hf.add(levels, centre: c); self.vhf.add(levels, centre: c) }
            },
            waterfall: { c, s, f in main { self.waterfall.add(s, floor: f, centre: c) } },
            audio: { speaker.live($0) },
            level: { v, o in main { self.level = (v, o) } },
            burst: { b in main { self.received(b) } }))
        running = true
        scanner?.start()
    }

    func stop() {
        stopPlaying()
        scanner?.stop()
        scanner = nil
        running = false
        session += 1        // nothing the old scanner still says counts any more
        save()
    }

    private func ended() { speaker.stop(); playing = nil; current = nil; scanner = nil; running = false; save() }

    /// Starts by itself when an Airspy is plugged in while nothing is running.
    private func watchForReceiver() {
        Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { _ in
            MainActor.assumeIsolated { if !self.running, !self.stoppedByUser, AirspySource.isConnected { self.start() } }
        }
    }
    /// Set by the Stop button, so the receiver isn't started again behind the user's back.
    private var stoppedByUser = false

    func toggleReceiver() {
        if running {
            stoppedByUser = true
            stop()
            activity = .stopped("")
            firstSweep = nil
        } else { start() }
    }

    var paused: Bool { activity == .paused }
    func togglePause() { scanner?.pause(!paused) }

    private func received(_ s: [Signal]) {
        signals = s
        if let c = current, let fresh = s.first(where: { $0.id == c.id }) { current = fresh }
        if Date().timeIntervalSince(lastSave) > 30 { save() }
    }

    private func save() {
        lastSave = Date()
        guard !isDemo, !signals.isEmpty, let data = try? JSONEncoder().encode(signals) else { return }
        try? FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        try? data.write(to: savedSignals)
    }

    // MARK: Listening

    func listen(_ s: Signal) {
        guard s.playable, running else { return }
        current = s
        playing = .live
        waterfall.clear()
        speaker.startLive()
        scanner?.listen(s.hz, s.mode)
    }

    func listen(hz: Double, mode: Mode? = nil) {
        guard AirspySource.covers(hz) else { return }
        let band = BandPlan.band(at: hz), mode = mode ?? band?.mode ?? .am
        guard mode != .none else { return }
        if mode == current?.mode || current == nil, let known = signals.first(where: { abs($0.hz - hz) < 50 && $0.mode == mode }) { return listen(known) }
        listen(Signal(id: "manual", hz: hz, mode: mode, name: BandPlan.landmark(near: hz)?.name ?? band?.name ?? "Between bands", band: band?.name ?? "",
                      category: band?.category ?? .other, snr: 0, firstSeen: Date(), lastSeen: Date()))
    }

    func playLoop(_ s: Signal) {
        guard s.loop != nil, speaker.startLoop(loops.audio(s.id)) else { return }
        scanner?.stopListening()     // the receiver goes on exploring while a recording plays
        current = s
        playing = .loop
    }

    func stopPlaying() {
        scanner?.stopListening()
        speaker.stop()
        playing = nil
        current = nil
    }

    var loopProgress: Double { speaker.loopProgress ?? 0 }
    func loopFile(_ s: Signal) -> URL { loops.audio(s.id) }

    // MARK: Sensors

    var listeningForSensors: Bool { activity == .sensors }
    var canReachSensors: Bool { isDemo || AirspySource.reachesSensors(converted: converted * 1e6) }

    func startSensors() {
        guard running, canReachSensors else { return }
        stopPlaying()
        scanner?.listenForSensors(true, converted: converted * 1e6)
    }
    func stopSensors() { scanner?.listenForSensors(false) }

    private func received(_ b: Burst) {
        if let r = Sensors.read(b) {
            let id = "\(r.model) \(r.id) \(r.channel ?? 0)"
            if let i = sensors.firstIndex(where: { $0.id == id }) { sensors[i].heard(r, b) } else { sensors.append(Sensor(id: id, r, b)) }
        } else if let d = Sensors.describe(b) {
            if let i = strangers.firstIndex(where: { $0.timing == d.timing }) {
                strangers[i].times += 1; strangers[i].lastSeen = b.time; strangers[i].snr = b.snr
                if !d.bits.isEmpty { strangers[i].bits = d.bits }
            } else {
                strangers.append(Stranger(timing: d.timing, bits: d.bits, snr: b.snr, lastSeen: b.time))
                if strangers.count > 30 { strangers.removeFirst() }
            }
        }
    }

    // MARK: What to show

    func count(_ c: Category?) -> Int { c == nil ? signals.count : signals.count { $0.category == c } }

    var shown: [Signal] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = signals.filter { s in
            (category == nil || s.category == category)
                && (q.isEmpty || s.name.lowercased().contains(q) || s.station?.lowercased().contains(q) == true || s.text?.lowercased().contains(q) == true || s.band.lowercased().contains(q) || megahertz(s.hz).contains(q))
        }
        switch sort {
        case .strength: return list.sorted { ($0.bare ? 0 : 1, $0.snr, $0.hz) > ($1.bare ? 0 : 1, $1.snr, $1.hz) }
        case .frequency: return list.sorted { $0.hz < $1.hz }
        case .recent: return list.sorted { ($0.lastSeen, $0.hz) > ($1.lastSeen, $1.hz) }
        }
    }
}

/// A wireless thermometer that has been understood.
struct Sensor: Identifiable {
    let id: String
    var reading: Reading
    var strengths: [Float]          // latest last, dB above the noise
    var offset: Double
    var lastSeen: Date
    var times = 1

    init(id: String, _ r: Reading, _ b: Burst) { self.id = id; reading = r; strengths = [b.snr]; offset = b.offset; lastSeen = b.time }
    mutating func heard(_ r: Reading, _ b: Burst) {
        reading = r; offset = b.offset; lastSeen = b.time; times += 1
        strengths = Array((strengths + [b.snr]).suffix(16))
    }
}

/// A transmission in a format the app doesn't know.
struct Stranger: Identifiable {
    var id: String { timing }
    let timing: String
    var bits: String
    var snr: Float
    var lastSeen: Date
    var times = 1
}

/// Strongest level seen in each column of one half of the map, dB above the noise.
struct Strip {
    static let columns = 1_200
    let range: ClosedRange<Double>
    private(set) var levels = [Float](repeating: 0, count: columns)

    init(range: ClosedRange<Double>) { self.range = range }
    var span: Double { range.upperBound - range.lowerBound }
    func fraction(_ hz: Double) -> Double { (hz - range.lowerBound) / span }
    mutating func clear() { levels = [Float](repeating: 0, count: Self.columns) }

    mutating func add(_ spectrum: [Float], centre: Double) {
        guard range.contains(centre) else { return }
        let bin = Rate.radio / Double(spectrum.count)
        var fresh: [Int: Float] = [:]
        for i in spectrum.indices {
            let offset = Double(i - spectrum.count / 2) * bin
            guard abs(offset) <= Detector.usable else { continue }
            let c = min(Self.columns - 1, max(0, Int(fraction(centre + offset) * Double(Self.columns))))
            fresh[c] = max(fresh[c] ?? 0, spectrum[i])
        }
        for (c, v) in fresh { levels[c] = max(v, levels[c] * 0.7) }
    }
}

/// Scrolling picture of the window around the station being listened to, newest line on top.
struct Waterfall {
    static let width = 768, height = 110
    private var pixels = [UInt8](repeating: 0, count: width * height * 4)
    private(set) var image: CGImage?
    private(set) var centre = 0.0

    /// One hue from dark to light, so brightness alone carries strength.
    private static let ramp: [(UInt8, UInt8, UInt8)] = (0..<256).map { i in
        let t = Double(i) / 255
        func mix(_ a: Double, _ b: Double, _ c: Double) -> UInt8 { UInt8(t < 0.5 ? a + (b - a) * t * 2 : b + (c - b) * (t - 0.5) * 2) }
        return (mix(10, 37, 225), mix(22, 125, 240), mix(34, 224, 255))
    }

    mutating func clear() { pixels = [UInt8](repeating: 0, count: Self.width * Self.height * 4); image = nil }

    mutating func add(_ spectrum: [Float], floor: Float, centre: Double) {
        self.centre = centre
        let row = Self.width * 4, per = spectrum.count / Self.width
        pixels.removeLast(row)
        var line = [UInt8](repeating: 255, count: row)
        let skip = (spectrum.count - per * Self.width) / 2
        for x in 0..<Self.width {
            let top = spectrum[(skip + x * per)..<(skip + (x + 1) * per)].max()!
            let c = Self.ramp[max(0, min(255, Int((dB(top / floor) - 3) / 42 * 255)))]
            line[x * 4] = c.0; line[x * 4 + 1] = c.1; line[x * 4 + 2] = c.2
        }
        pixels = line + pixels
        let data = CGDataProvider(data: Data(pixels) as CFData)!
        image = CGImage(width: Self.width, height: Self.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: row,
                        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                        provider: data, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
    /// Width of spectrum the picture shows.
    static let span = Rate.radio * Double(width * (4096 / width)) / 4096
}

func megahertz(_ hz: Double) -> String {
    hz < 1e6 ? String(format: "%.1f kHz", hz / 1e3).replacingOccurrences(of: ".0 kHz", with: " kHz")
        : String(format: hz > 87e6 && hz < 108.01e6 ? "%.1f MHz" : "%.4f MHz", hz / 1e6).replacingOccurrences(of: "0 MHz", with: " MHz")
}
