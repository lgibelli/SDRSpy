import Foundation

/// Delivers samples at `Rate.radio` around a chosen frequency.
protocol RadioSource: AnyObject {
    var title: String { get }
    /// Retunes and throws away samples that belong to the previous frequency.
    func tune(_ hz: Double)
    /// The next `Rate.block` samples, or nil once the radio is gone.
    func read() -> IQ?
    func close()
}

enum RadioError: LocalizedError {
    case notFound, busy
    var errorDescription: String? {
        switch self {
        case .notFound: "No Airspy HF+ found. Plug it in, or try the demo."
        case .busy: "The Airspy is plugged in but won’t open. Quit any other radio app that is using it."
        }
    }
}

final class AirspySource: RadioSource {
    let title = "Airspy HF+"
    private var device: OpaquePointer?
    private let lock = NSCondition()
    private var re: [Float] = [], im: [Float] = []
    private var alive = true

    static var isConnected: Bool { airspyhf_list_devices(nil, 0) > 0 }

    /// What the receiver can really hear. Outside this it reports success but stays where it was.
    static let coverage = [60_000.0...31_000_000.0, 60_000_000.0...260_000_000.0]
    static func covers(_ hz: Double) -> Bool { coverage.contains { $0.contains(hz) } }

    init() throws {
        guard Self.isConnected else { throw RadioError.notFound }
        guard airspyhf_open(&device) == 0 else { throw RadioError.busy }
        airspyhf_set_samplerate(device, UInt32(Rate.radio))
        airspyhf_set_hf_agc(device, 1)
        let me = Unmanaged.passUnretained(self).toOpaque()
        guard airspyhf_start(device, { transfer in
            let t = transfer!.pointee
            Unmanaged<AirspySource>.fromOpaque(t.ctx).takeUnretainedValue().receive(t.samples, Int(t.sample_count))
            return 0
        }, me) == 0 else { airspyhf_close(device); throw RadioError.busy }
    }

    private func receive(_ p: UnsafeMutablePointer<airspyhf_complex_float_t>, _ n: Int) {
        lock.lock()
        if re.count > Int(Rate.radio) { re.removeAll(keepingCapacity: true); im.removeAll(keepingCapacity: true) }  // reader stalled
        for i in 0..<n { re.append(p[i].re); im.append(p[i].im) }
        lock.signal()
        lock.unlock()
    }

    func tune(_ hz: Double) {
        guard Self.covers(hz) else { return }
        airspyhf_set_freq(device, UInt32(hz))
        // Measured: the level settles 28 ms after the call, including data already on its way.
        drop(seconds: 0.05)
    }

    private func drop(seconds: Double) {
        lock.lock(); re.removeAll(keepingCapacity: true); im.removeAll(keepingCapacity: true); lock.unlock()
        for _ in 0..<Int(seconds * Rate.radio / Double(Rate.block)) { if read() == nil { return } }
    }

    func read() -> IQ? {
        lock.lock()
        defer { lock.unlock() }
        let limit = Date(timeIntervalSinceNow: 2)
        while re.count < Rate.block {
            if !alive || !lock.wait(until: limit) { alive = false; return nil }
        }
        let out = IQ(re: Array(re[..<Rate.block]), im: Array(im[..<Rate.block]))
        re.removeFirst(Rate.block); im.removeFirst(Rate.block)
        return out
    }

    func close() {
        lock.lock(); alive = false; lock.signal(); lock.unlock()
        if let device { airspyhf_stop(device); airspyhf_close(device) }
        device = nil
    }
}

/// A made-up but lively radio world, for trying the app without a receiver and for tests.
final class DemoSource: RadioSource {
    struct Station { var hz: Double; var mode: Mode; var level: Float; var tone: Double; var every = 0.0; var lasts = 0.0 }

    let title = "Demo"
    static let stations: [Station] = [
        .init(hz: 999_000, mode: .am, level: -45, tone: 440), .init(hz: 1_215_000, mode: .am, level: -62, tone: 330),
        .init(hz: 6_070_000, mode: .am, level: -50, tone: 523), .init(hz: 7_074_000, mode: .usb, level: -70, tone: 1_450),
        .init(hz: 7_125_000, mode: .lsb, level: -65, tone: 900, every: 20, lasts: 12), .init(hz: 9_420_000, mode: .am, level: -55, tone: 392),
        .init(hz: 14_250_000, mode: .usb, level: -68, tone: 800, every: 15, lasts: 10), .init(hz: 14_074_000, mode: .usb, level: -72, tone: 1_200),
        .init(hz: 88_500_000, mode: .wfm, level: -48, tone: 440), .init(hz: 91_200_000, mode: .wfm, level: -55, tone: 587),
        .init(hz: 99_800_000, mode: .wfm, level: -40, tone: 659), .init(hz: 104_400_000, mode: .wfm, level: -52, tone: 494),
        .init(hz: 124_350_000, mode: .am, level: -70, tone: 700, every: 25, lasts: 8),
        .init(hz: 145_650_000, mode: .nfm, level: -66, tone: 600, every: 18, lasts: 12), .init(hz: 145_725_000, mode: .nfm, level: -74, tone: 500),
    ]
    private var centre = 100e6
    private var clock = 0.0
    private var phases = [Double](repeating: 0, count: stations.count)
    private let realtime: Bool
    private var started = Date()
    private var delivered = 0.0

    init(realtime: Bool = true) { self.realtime = realtime }

    func tune(_ hz: Double) { centre = hz; started = Date(); delivered = 0 }

    func read() -> IQ? {
        let n = Rate.block
        var x = IQ(re: [Float](repeating: 0, count: n), im: [Float](repeating: 0, count: n))
        let noise: Float = 6e-5
        for i in 0..<n { x.re[i] = .random(in: -noise...noise) + .random(in: -noise...noise); x.im[i] = .random(in: -noise...noise) + .random(in: -noise...noise) }
        for (k, s) in Self.stations.enumerated() where abs(s.hz - centre) < Rate.radio / 2 - 80_000 {
            if s.every > 0, clock.truncatingRemainder(dividingBy: s.every) > s.lasts { continue }
            let a = pow(10, s.level / 20), offset = 2 * Double.pi * (s.hz - centre) / Rate.radio
            for i in 0..<n {
                let t = clock + Double(i) / Rate.radio
                let audio = sin(2 * .pi * s.tone * t) * (0.6 + 0.4 * sin(2 * .pi * 3 * t))
                var amp = a, step = offset
                switch s.mode {
                case .wfm: step += 2 * .pi * 50_000 * audio / Rate.radio
                case .nfm: step += 2 * .pi * 2_500 * audio / Rate.radio
                case .am: amp *= Float(1 + 0.6 * audio)
                case .usb: step += 2 * .pi * s.tone / Rate.radio
                case .lsb: step -= 2 * .pi * s.tone / Rate.radio
                default: break
                }
                phases[k] += step
                x.re[i] += amp * Float(cos(phases[k])); x.im[i] += amp * Float(sin(phases[k]))
            }
            phases[k].formTruncatingRemainder(dividingBy: 2 * .pi)
        }
        clock += Double(n) / Rate.radio
        delivered += Double(n) / Rate.radio
        if realtime { Thread.sleep(forTimeInterval: max(0, delivered - Date().timeIntervalSince(started))) }
        return x
    }

    func close() {}
}
