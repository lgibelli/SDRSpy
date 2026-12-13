import XCTest

final class RecordingTests: XCTestCase {
    private var folder = URL.temporaryDirectory
    override func setUp() { folder = URL.temporaryDirectory.appending(path: UUID().uuidString) }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func recording(_ age: Double, _ kind: Recording.Kind = .chatter) -> Recording {
        Recording(kind: kind, hz: 145_650_000, mode: .nfm, name: "Test", band: "2 m", category: .ham, start: Date().addingTimeInterval(-age), seconds: 1, snr: 20)
    }
    private let sound = (0..<24_000).map { Int16(8_000 * sin(Double($0) * 0.1)) }

    func testOldOnesGoAndSavedOnesStay() throws {
        let store = RecordingStore(folder: folder)
        store.days = 2
        let new = recording(60), old = recording(3 * 86_400), kept = recording(1.9 * 86_400)
        for r in [new, kept] { store.add(r, samples: sound) }
        store.save(kept, true, note: "Keep this")
        store.mark([kept], heard: true)
        store.add(old, samples: sound)
        store.tidy(now: Date().addingTimeInterval(86_400))      // the next day
        store.wait()
        XCTAssertEqual(store.recordings.map(\.id), [new.id, kept.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url(old).path))

        // Everything is still there after a restart, and the library even when the list is lost.
        XCTAssertEqual(RecordingStore(folder: folder).recordings.map(\.id), [new.id, kept.id])
        try FileManager.default.removeItem(at: folder.appending(path: "Recordings/recordings.json"))
        let again = RecordingStore(folder: folder).recordings
        XCTAssertEqual(again.map(\.id), [kept.id])
        XCTAssertEqual(again.first?.note, "Keep this")
        XCTAssertEqual(again.first?.heard, true)
    }

    func testAFinishedFileCanGoStraightToTheLibrary() {
        let store = RecordingStore(folder: folder)
        let r = recording(10)
        store.add(r, samples: sound)
        store.wait()
        let copy = recording(5)
        store.keep(store.url(r), as: copy)
        store.wait()
        XCTAssertEqual(store.recordings.filter(\.saved).map(\.id), [copy.id])
        XCTAssertEqual(RecordingStore(folder: folder).recordings.count, 2)
    }

    func testOnlyTheNewestOfConstantSignalsAreKept() {
        let store = RecordingStore(folder: folder)
        for i in 0..<(RecordingStore.perSignal + 3) { store.add(recording(Double(i), .visit), samples: sound) }
        store.add(recording(500), samples: sound)
        store.wait()
        XCTAssertEqual(store.recordings.count, RecordingStore.perSignal + 1)
    }

    // MARK: Chatter

    func testConstantTransmissionsAreNotChatter() {
        let start = Date()
        var radio = Channel(hz: 128e6, mode: .am, since: start), tower = radio
        for i in 0..<60 { radio.look(true); tower.look(i % 3 == 0) }
        XCTAssertFalse(radio.isConstant(now: start.addingTimeInterval(600)))
        XCTAssertTrue(radio.isConstant(now: start.addingTimeInterval(2_000)))
        XCTAssertFalse(tower.isConstant(now: start.addingTimeInterval(2_000)))
        tower.endless = 2
        XCTAssertTrue(tower.isConstant(now: start))
    }

    func testPlanFollowsTheUsersChoices() {
        func d(_ hz: Double, _ mode: Mode) -> Detection { Detection(hz: hz, mode: mode, name: "", band: "", category: .other, snr: 20, bare: false, tolerance: 1_000) }
        var plan = ChatterPlan()
        XCTAssertTrue(plan.covers(d(124_350_000, .am)))
        XCTAssertTrue(plan.covers(d(145_650_000, .nfm)))
        XCTAssertFalse(plan.covers(d(99_800_000, .wfm)))
        XCTAssertFalse(plan.covers(d(144_800_000, .nfm)), "packet radio")
        XCTAssertFalse(plan.covers(d(131_725_000, .am)), "aircraft data")
        plan.blocked = [.init(hz: 124_350_000, name: "", since: Date())]
        XCTAssertFalse(plan.covers(d(124_350_000, .am)))
        XCTAssertTrue(plan.covers(d(124_375_000, .am)))
        plan.places = [.ham]
        XCTAssertFalse(plan.covers(d(124_375_000, .am)))
        XCTAssertTrue(plan.windows.allSatisfy { w in BandPlan.bands.contains { ChatterPlan.place($0) == .ham && $0.range.upperBound > w - Detector.usable && $0.range.lowerBound < w + Detector.usable } })
    }

    // MARK: Voice filter

    func testVoiceFilterTakesNoiseAway() {
        let filter = VoiceFilter()
        XCTAssertTrue(filter.isReady)
        let noise = (0..<96_000).map { _ in Float.random(in: -0.2...0.2) }
        var out: [Float] = []
        for i in stride(from: 0, to: noise.count, by: 800) { out += filter(Array(noise[i..<min(noise.count, i + 800)])) }
        XCTAssertEqual(out.count, noise.count)
        func power(_ x: ArraySlice<Float>) -> Float { x.reduce(0) { $0 + $1 * $1 } / Float(x.count) }
        XCTAssertLessThan(dB(power(out.suffix(48_000)) / power(noise.suffix(48_000))), -10)
    }

    // MARK: Famous signals

    func testTimetable() {
        let vatican = Famous.all.first { $0.name == "Radio Vaticana" }!
        func utc(_ day: Int, _ hour: Int, _ minute: Int) -> Date { DateComponents(calendar: .init(identifier: .gregorian), timeZone: .gmt, year: 2026, month: 12, day: day, hour: hour, minute: minute).date! }
        XCTAssertEqual(vatican.onAir(utc(14, 17, 20)).map(\.what), ["French for Africa", "English"])     // a Monday
        XCTAssertEqual(vatican.onAir(utc(13, 6, 30)).map(\.what), ["Mass in Latin"])                    // a Sunday
        XCTAssertTrue(vatican.onAir(utc(14, 6, 30)).isEmpty)
        XCTAssertEqual(vatican.next(after: utc(14, 3, 0))?.slot.what, "Russian")
        XCTAssertEqual(vatican.next(after: utc(14, 3, 0))?.starts, utc(14, 5, 0))
        XCTAssertTrue(vatican.onAir(DateComponents(calendar: .init(identifier: .gregorian), timeZone: .gmt, year: 2027, month: 4, day: 5, hour: 17, minute: 20).date!).isEmpty)
        for f in Famous.all { for p in f.places { XCTAssertTrue(AirspySource.covers(p.hz), "\(f.name) \(p.hz)") } }
    }
}
