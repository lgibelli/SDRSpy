import Foundation
import IOKit.ps

/// A Mac with little to do can make noise from 70 to 180 MHz, probably because its power supply works in bursts at light
/// loads. Measured on one MacBook Air M5: 10 dB at 137.9 MHz. One busy core ends it within 0.2 s and takes about 6 W.
/// Work at background priority, or with short pauses, isn't enough.
final class BusyCore {
    private var thread: Thread?

    var on: Bool {
        get { thread != nil }
        set {
            guard newValue != on else { return }
            thread?.cancel()
            thread = newValue ? Self.work() : nil
        }
    }
    deinit { thread?.cancel() }

    private static func work() -> Thread {
        let t = Thread {
            var x = 1.0
            while !Thread.current.isCancelled, x > 0 { for _ in 0..<100_000 { x = (x + 1).squareRoot() } }
        }
        t.qualityOfService = .userInteractive
        t.start()
        return t
    }

    static var pluggedIn: Bool { IOPSGetProvidingPowerSourceType(nil)?.takeUnretainedValue() as String? == kIOPMACPowerKey }
}
