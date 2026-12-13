import Foundation

/// Takes noise away from speech, using RNNoise and its smaller model.
final class VoiceFilter {
    private static let model: OpaquePointer? = {
        guard let url = Bundle(for: VoiceFilter.self).url(forResource: "weights", withExtension: "bin") else { return nil }
        return rnnoise_model_from_filename(url.path)
    }()
    private let state: OpaquePointer?
    private var rest: [Float] = []

    init() { state = Self.model.flatMap { rnnoise_create($0) } }
    deinit { if let state { rnnoise_destroy(state) } }
    var isReady: Bool { state != nil }

    /// `x` at 48 kHz. Works in steps of 10 ms and keeps what is left over for the next call.
    func callAsFunction(_ x: [Float]) -> [Float] {
        guard let state else { return x }
        rest += x.map { $0 * 32_767 }
        let n = rest.count / 480 * 480
        guard n > 0 else { return [] }
        var out = [Float](repeating: 0, count: n)
        rest.withUnsafeBufferPointer { r in
            out.withUnsafeMutableBufferPointer { o in
                for i in stride(from: 0, to: n, by: 480) { _ = rnnoise_process_frame(state, o.baseAddress! + i, r.baseAddress! + i) }
            }
        }
        rest.removeFirst(n)
        return out.map { $0 / 32_767 }
    }
}
