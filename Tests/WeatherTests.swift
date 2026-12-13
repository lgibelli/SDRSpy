import XCTest

/// Receives made-up weather satellites: noise, Doppler shift, damaged frames and interfering carriers included.
final class WeatherTests: XCTestCase {
    private func gauss() -> Float { (-2 * log(Float.random(in: 1e-9...1))).squareRoot() * cos(2 * .pi * Float.random(in: 0...1)) }

    private let scene: (Int, Int, Int) -> UInt8 = { channel, x, y in UInt8(60 + (x / 8 + channel) % 100 + (y / 16) % 40) }

    /// Seconds of the satellite as the receiver hands it over, `shift` Hz off and changing by 30 Hz a second.
    private func pass(_ seconds: Double, clean db: Double, shift: Double, use: (Demodulator) -> Void) {
        let sender = LRPTSender(quality: 70, scene: scene), d = Demodulator(mode: .lrpt, offset: 0)
        var phase = 0.0, t = 0.0
        for _ in 0..<Int(seconds * 100) {
            let z = sender.samples(7_680)
            var x = z, power: Float = 0
            for i in 0..<z.count { power += z.re[i] * z.re[i] + z.im[i] * z.im[i] }
            let sigma = Float((Double(power) / Double(z.count) * Rate.radio / LRPT.symbols / pow(10, db / 10) / 2).squareRoot())
            for i in 0..<z.count {
                phase += 2 * .pi * (shift - 30 * t) / Rate.radio; t += 1 / Rate.radio
                let c = Float(cos(phase)), s = Float(sin(phase))
                x.re[i] = z.re[i] * c - z.im[i] * s + sigma * gauss(); x.im[i] = z.re[i] * s + z.im[i] * c + sigma * gauss()
            }
            _ = d.process(x)
            use(d)
        }
    }

    func testSatelliteIsReceivedThroughNoiseAndDoppler() {
        var picture = WeatherPicture()
        let receiver = LRPTReceiver(), frames = LRPTFrames { picture.add($0) }
        pass(6, clean: 4, shift: 2_900) { frames.feed(receiver.process($0.baseband)) }
        XCTAssertGreaterThan(frames.good, 35)          // about 8.8 a second are sent
        XCTAssertEqual(frames.bad, 0)
        XCTAssertGreaterThanOrEqual(picture.lines, 16)
        XCTAssertEqual(receiver.offset ?? 0, 2_900, accuracy: 200)
    }

    func testPictureShowsWhatWasSent() {
        var picture = WeatherPicture()
        let receiver = LRPTReceiver(), frames = LRPTFrames { picture.add($0) }
        pass(8, clean: 15, shift: 500) { frames.feed(receiver.process($0.baseband)) }
        let (rows, points) = picture.channels()
        XCTAssertEqual(Set(points.keys), [64, 65, 68])
        XCTAssertGreaterThan(rows, 24)
        let width = WeatherPicture.width
        for (channel, p) in points {
            XCTAssertEqual(p.count, rows * width)
            // The first lines are lost before the signal is found, so the picture starts some strips in.
            let off = stride(from: 0, to: 80, by: 8).map { start -> Int in
                (8..<rows - 8).reduce(0) { sum, y in sum + stride(from: 3, to: width, by: 41).reduce(0) { $0 + abs(Int(p[y * width + $1]) - Int(scene(channel, $1, y + start))) } } / ((rows - 16) * (width / 41))
            }.min()!
            XCTAssertLessThan(off, 4, "channel \(channel)")
        }
        // Turned, the last point comes first.
        let up = picture.pictures(turned: false), down = picture.pictures(turned: true)
        XCTAssertEqual(up.map(\.name), ["Daylight", "Infrared"])
        XCTAssertEqual(Array(up[0].picture.rgb.prefix(3)), Array(down[0].picture.rgb.suffix(3)))
        XCTAssertEqual(up[0].picture.rgb.count, up[0].picture.width * up[0].picture.height * 3)
    }

    func testDamagedFramesAreRepairedOrRefused() {
        let sender = LRPTSender(scene: scene), good = Array(sender.frame().suffix(1_020))
        for (errors, repairable) in [(0, true), (16, true), (17, false)] {
            var f = good
            for k in 0..<errors { f[k * 4] ^= UInt8.random(in: 1...255) }   // every fourth byte belongs to the same block
            let ok = ReedSolomon.repair(&f) != nil
            XCTAssertEqual(ok, repairable, "\(errors) wrong bytes")
            if ok { XCTAssertEqual(f, good) }
        }
    }

    func testOnlyASatelliteCountsAsOne() {
        let fft = Spectrum(16_384), n = 38_400
        for carriers in 0...3 {
            for _ in 0..<25 {
                var z = IQ()
                z.re = (0..<n).map { _ in gauss() }; z.im = (0..<n).map { _ in gauss() }
                for _ in 0..<carriers {
                    let w = 2 * .pi * Double.random(in: -70_000...70_000) / LRPT.rate, a = Float.random(in: 0.1...5)
                    for i in 0..<n { z.re[i] += a * Float(cos(w * Double(i))); z.im[i] += a * Float(sin(w * Double(i))) }
                }
                XCTAssertLessThan(LRPTReceiver.find(z, fft).strength, LRPTReceiver.present)
            }
        }
        var z = IQ()
        pass(0.22, clean: 1, shift: -3_000) { z.re += $0.baseband.re; z.im += $0.baseband.im }
        let found = LRPTReceiver.find(z, fft)
        XCTAssertGreaterThan(found.strength, LRPTReceiver.present * 2)
        XCTAssertEqual(found.offset, -3_000, accuracy: 30)
    }

    func testDirectionFollowsTheTimeOfDay() {
        var utc = Calendar(identifier: .gregorian); utc.timeZone = .gmt
        func at(_ hour: Int) -> Date { utc.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: hour))! }
        XCTAssertTrue(WeatherSatellite.fliesNorth(at(20), calendar: utc))
        XCTAssertFalse(WeatherSatellite.fliesNorth(at(9), calendar: utc))
    }
}

final class BusyCoreTests: XCTestCase {
    func testKeepsACoreBusyOnlyWhileOn() {
        func used(_ seconds: Double) -> Double { let a = clock(); Thread.sleep(forTimeInterval: seconds); return Double(clock() - a) / Double(CLOCKS_PER_SEC) }
        let core = BusyCore()
        core.on = true
        XCTAssertGreaterThan(used(0.5), 0.1)
        core.on = false
        XCTAssertFalse(core.on)
        _ = used(0.1)
        XCTAssertLessThan(used(0.5), 0.1)
    }
}
