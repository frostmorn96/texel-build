import AVFoundation
import os

/// Plays the core's audio. The core pushes 16-bit stereo frames into a ring buffer and an AVAudioSourceNode drains it.
/// The app's audio session is `.ambient` with mixWithOthers (`.playback` while a game plays, when the player lets games
/// sound in Silent Mode; see `GameSound`), so a music app keeps playing underneath.
///
/// iOS stops the engine whenever the output changes format (AirPlay or a TV cable connecting or disconnecting,
/// headphones with another sample rate), after an interruption such as a phone call, and when its audio services
/// restart. Nothing starts it again by itself, so the game went silent until it was reopened (reported for PSP games
/// on a TV, Dec 2026). `recover` starts it again each time.
final class GameAudio {
    /// Output gain, 0 to 1. Driven by the Game level in the quick menu.
    var gain: Float = 1
    /// Frames received from the core since start, for diagnostics.
    private(set) var totalFrames = 0

    let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    private var format: AVAudioFormat?
    private var observers: [NSObjectProtocol] = []
    private var lock = os_unfair_lock()
    private let capacity = 16_384
    private var ring: [Int16]
    private var readIndex = 0
    private var count = 0

    init() {
        ring = [Int16](repeating: 0, count: capacity * 2)
    }

    func start(sampleRate: Double) {
        guard node == nil, sampleRate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }
        let source = AVAudioSourceNode { [unowned self] _, _, frameCount, bufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            let left = buffers[0].mData?.assumingMemoryBound(to: Float.self)
            let right = buffers.count > 1 ? buffers[1].mData?.assumingMemoryBound(to: Float.self) : nil
            let scale = self.gain / 32_768
            os_unfair_lock_lock(&self.lock)
            for frame in 0..<Int(frameCount) {
                if self.count > 0 {
                    left?[frame] = Float(self.ring[self.readIndex * 2]) * scale
                    right?[frame] = Float(self.ring[self.readIndex * 2 + 1]) * scale
                    self.readIndex = (self.readIndex + 1) % self.capacity
                    self.count -= 1
                } else {
                    left?[frame] = 0
                    right?[frame] = 0
                }
            }
            os_unfair_lock_unlock(&self.lock)
            return noErr
        }
        node = source
        self.format = format
        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        try? engine.start()
        observe()
    }

    func stop() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        engine.stop()
        if let node { engine.detach(node) }
        node = nil
        format = nil
    }

    private func observe() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
                self?.recover("output changed")
            },
            center.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
                self?.recover("route changed")
            },
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let type = (note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt).flatMap(AVAudioSession.InterruptionType.init)
                if type == .ended { self?.recover("interruption ended") }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                self?.recover("audio services restarted")
            },
        ]
    }

    /// Starts the engine again if the system stopped it while a game is open. The source keeps its own format (the
    /// core's sample rate); the mixer's link to the output is made again so it takes the new output's format.
    func recover(_ reason: String, retry: Bool = true) {
        guard let node, let format, !engine.isRunning else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        let output = engine.outputNode.outputFormat(forBus: 0)
        if output.sampleRate > 0, output.channelCount > 0 {
            engine.connect(node, to: engine.mainMixerNode, format: format)
            engine.connect(engine.mainMixerNode, to: engine.outputNode, format: output)
            try? engine.start()
        }
        #if DEBUG
        NSLog("texel-audio recover (%@): running=%d output=%@", reason, engine.isRunning ? 1 : 0, engine.outputNode.outputFormat(forBus: 0).description)
        #endif
        // A new output can take a moment to be ready: try once more.
        if !engine.isRunning, retry {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) { [weak self] in self?.recover(reason, retry: false) }
        }
    }

    /// Called on the emulation thread. When the buffer is full (fast-forward) the oldest audio is dropped.
    func push(_ samples: UnsafePointer<Int16>, frames: Int) {
        os_unfair_lock_lock(&lock)
        for frame in 0..<frames {
            if count == capacity {
                readIndex = (readIndex + 1) % capacity
                count -= 1
            }
            let writeIndex = (readIndex + count) % capacity
            ring[writeIndex * 2] = samples[frame * 2]
            ring[writeIndex * 2 + 1] = samples[frame * 2 + 1]
            count += 1
        }
        totalFrames += frames
        os_unfair_lock_unlock(&lock)
    }

    /// Frames waiting to be played.
    var buffered: Int {
        os_unfair_lock_lock(&lock)
        defer { os_unfair_lock_unlock(&lock) }
        return count
    }

    func flush() {
        os_unfair_lock_lock(&lock)
        count = 0
        os_unfair_lock_unlock(&lock)
    }
}
