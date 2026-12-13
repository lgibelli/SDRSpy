import AVFoundation

/// Plays live audio as it arrives and loops recorded minutes.
final class Speaker {
    private let engine = AVAudioEngine()
    private let lock = NSLock()
    private var ring: [Float] = []
    private var filling = true
    private var player: AVAudioPlayer?
    var volume: Float = 0.8 { didSet { engine.mainMixerNode.outputVolume = volume; player?.volume = volume } }

    init() {
        let format = AVAudioFormat(standardFormatWithSampleRate: Rate.audio, channels: 1)!
        let node = AVAudioSourceNode(format: format) { [unowned self] _, _, frames, list in
            let out = UnsafeMutableAudioBufferListPointer(list)[0].mData!.assumingMemoryBound(to: Float.self)
            let want = Int(frames)
            lock.lock()
            // Start only with a small reserve, so uneven delivery doesn't crackle.
            if filling, ring.count > 9_600 { filling = false }
            let have = filling ? 0 : min(want, ring.count)
            for i in 0..<have { out[i] = ring[i] }
            if have > 0 { ring.removeFirst(have) }
            if have < want { filling = true }
            lock.unlock()
            for i in have..<want { out[i] = 0 }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        engine.mainMixerNode.outputVolume = volume
    }

    func live(_ samples: [Float]) {
        lock.lock()
        ring += samples
        if ring.count > 38_400 { ring.removeFirst(ring.count - 14_400) }   // never lag more than 0.8 s
        lock.unlock()
    }

    func startLive() {
        stop()
        do { try engine.start() } catch { NSLog("Audio: \(error.localizedDescription)") }
    }

    func startLoop(_ url: URL) -> Bool {
        stop()
        guard let p = try? AVAudioPlayer(contentsOf: url) else { return false }
        p.numberOfLoops = -1
        p.volume = volume
        player = p
        return p.play()
    }

    var loopProgress: Double? { player.map { $0.duration > 0 ? $0.currentTime / $0.duration : 0 } }

    func stop() {
        engine.pause()
        player?.stop()
        player = nil
        lock.withLock { ring = []; filling = true }
    }
}
