import AVFoundation
import Observation
import UIKit

/// Menu music and interface sounds, each with its own level.
/// The music is one of the bundled pieces (`MenuTrack`), looped; the interface sounds are short synthesised tones.
@Observable
final class MenuAudio {
    var musicLevel: Double {
        didSet {
            UserDefaults.standard.set(musicLevel, forKey: "musicLevel")
            if musicLevel > 0 { lastAudibleLevel = musicLevel }
            apply()
        }
    }

    var soundLevel: Double {
        didSet {
            UserDefaults.standard.set(soundLevel, forKey: "soundLevel")
            state.sound = Float(soundLevel)
        }
    }

    /// The piece the menus play: the player's own choice, or Texel's default.
    var track: MenuTrack {
        didSet {
            UserDefaults.standard.set(track.rawValue, forKey: MenuTrack.preferenceKey)
            apply()
        }
    }

    /// The piece being listened to in Settings › Menu music. It plays even with menu music off.
    private(set) var previewing: MenuTrack?

    /// Menu music on or off, for a switch: off remembers the level to come back to.
    var musicOn: Bool {
        get { musicLevel > 0 }
        set { musicLevel = newValue ? max(lastAudibleLevel, 0.1) : 0 }
    }

    enum Cue { case move, confirm, back }

    /// Values the render callback reads. Plain floats, written from the main thread.
    private final class RenderState {
        var sound: Float = 0
        var blipFrequency: Float = 0
        var blipRemaining = 0
        var blipLength = 1
        var blipPhase: Float = 0
    }

    @ObservationIgnored private let state = RenderState()
    @ObservationIgnored private let engine = AVAudioEngine()
    @ObservationIgnored private let musicPlayer = AVAudioPlayerNode()
    @ObservationIgnored private var configured = false
    /// True while a game's player is on screen: menu music is silent and the engine stops when idle,
    /// so it doesn't run beside the game's audio for the whole session.
    @ObservationIgnored private var gamePlaying = false
    /// The player's own music was playing when Texel last looked: menu music stays out of its way.
    @ObservationIgnored private var otherAudio = false
    @ObservationIgnored private var appActive = true
    /// Bumped by every sound; an idle stop only runs if no newer sound followed it.
    @ObservationIgnored private var idleGeneration = 0
    @ObservationIgnored private var lastAudibleLevel = MenuMusicPolicy.standardLevel
    /// The piece on the player node now, and a number that changes whenever it does, so passes queued for an earlier
    /// piece don't queue more of it.
    @ObservationIgnored private var loaded: MenuTrack?
    @ObservationIgnored private var musicGeneration = 0
    @ObservationIgnored private var fadeTimer: Timer?
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    init() {
        let defaults = UserDefaults.standard
        // Menu music is on from the first launch. It follows the silent switch, stops for a game and stays quiet
        // while the player's own music is playing; a level of 0 chosen earlier is kept.
        musicLevel = defaults.object(forKey: "musicLevel") as? Double ?? MenuMusicPolicy.standardLevel
        soundLevel = defaults.object(forKey: "soundLevel") as? Double ?? 0.4
        track = MenuTrack.chosen(defaults)
        state.sound = Float(soundLevel)
        if musicLevel > 0 { lastAudibleLevel = musicLevel }
        observe()
    }

    deinit { observers.forEach(NotificationCenter.default.removeObserver) }

    private var policy: MenuMusicPolicy {
        MenuMusicPolicy(level: musicLevel, chosen: track, preview: previewing, gamePlaying: gamePlaying,
                        otherAudio: otherAudio, appActive: appActive)
    }

    func resumeIfWanted() {
        otherAudio = AVAudioSession.sharedInstance().isOtherAudioPlaying
        apply()
    }

    func setGamePlaying(_ playing: Bool) {
        guard playing != gamePlaying else { return }
        gamePlaying = playing
        if playing {
            previewing = nil
            idleGeneration += 1
        } else {
            otherAudio = AVAudioSession.sharedInstance().isOtherAudioPlaying
        }
        apply()
    }

    /// Plays `track` so it can be heard before it is chosen or voted for; nil goes back to the menus' own music.
    func preview(_ track: MenuTrack?) {
        guard track != previewing else { return }
        previewing = track
        apply()
    }

    func play(_ cue: Cue) {
        guard soundLevel > 0 else { return }
        startIfNeeded()
        let (frequency, milliseconds): (Float, Int) = switch cue {
        case .move: (880, 35)
        case .confirm: (1320, 90)
        case .back: (520, 70)
        }
        state.blipFrequency = frequency
        state.blipLength = max(1, 44_100 * milliseconds / 1000)
        state.blipPhase = 0
        state.blipRemaining = state.blipLength
        scheduleIdleStop()
    }

    // MARK: Music

    /// Brings the player node in line with `policy`: the right piece at the right level, or silence.
    private func apply() {
        guard let target = policy.playing else {
            guard loaded != nil else { scheduleIdleStop(); return }
            let generation = musicGeneration
            fade(to: 0, over: gamePlaying ? 0.35 : 0.6) { [weak self] in
                guard let self, generation == self.musicGeneration, self.policy.playing == nil else { return }
                self.unload()
                #if DEBUG
                NSLog("texel-test menuMusic stopped (game %d)", self.gamePlaying ? 1 : 0)
                #endif
                // A game has its own audio: the menus' engine stops at once instead of idling beside it.
                if self.gamePlaying, self.engine.isRunning { self.engine.pause() } else { self.scheduleIdleStop() }
            }
            return
        }
        if loaded == target.track, engine.isRunning, musicPlayer.isPlaying {
            fade(to: target.volume, over: 0.25)
            return
        }
        if loaded != nil, loaded != target.track {
            // Another piece: the one playing fades out first.
            let generation = musicGeneration
            fade(to: 0, over: 0.3) { [weak self] in
                guard let self, generation == self.musicGeneration else { return }
                self.unload()
                self.apply()
            }
            return
        }
        start(target)
    }

    private func start(_ target: MenuMusicPolicy.Playing) {
        guard let url = target.track.url, let file = try? AVAudioFile(forReading: url) else { return }
        fadeTimer?.invalidate()
        fadeTimer = nil
        if !configured { configure() }
        musicGeneration += 1
        let generation = musicGeneration
        musicPlayer.stop()
        engine.disconnectNodeOutput(musicPlayer)
        engine.connect(musicPlayer, to: engine.mainMixerNode, format: file.processingFormat)
        if !engine.isRunning { try? engine.start() }
        guard engine.isRunning else { return }
        // Two passes are always queued: when one ends the next is already waiting, and a third is added.
        queuePass(file, generation: generation)
        queuePass(file, generation: generation)
        musicPlayer.volume = 0
        musicPlayer.play()
        loaded = target.track
        #if DEBUG
        NSLog("texel-test menuMusic playing %@ at %.2f (engine %d, player %d)", target.track.rawValue, target.volume,
              engine.isRunning ? 1 : 0, musicPlayer.isPlaying ? 1 : 0)
        #endif
        fade(to: target.volume, over: 1.2)
    }

    private func queuePass(_ file: AVAudioFile, generation: Int) {
        MenuMusicLoop.queuePass(file, on: musicPlayer) { [weak self] in
            DispatchQueue.main.async {
                guard let self, generation == self.musicGeneration, self.loaded != nil else { return }
                self.queuePass(file, generation: generation)
            }
        }
    }

    private func unload() {
        musicGeneration += 1
        fadeTimer?.invalidate()
        fadeTimer = nil
        if configured { musicPlayer.stop() }
        loaded = nil
    }

    /// Moves the music's level to `level` in small steps; `then` runs when it gets there.
    private func fade(to level: Float, over seconds: TimeInterval, then: (() -> Void)? = nil) {
        fadeTimer?.invalidate()
        fadeTimer = nil
        let from = musicPlayer.volume
        guard configured, engine.isRunning, abs(from - level) > 0.001 else {
            if configured { musicPlayer.volume = level }
            then?()
            return
        }
        let steps = max(1, Int(seconds / 0.03))
        var step = 0
        fadeTimer = Timer.scheduledTimer(withTimeInterval: seconds / Double(steps), repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            step += 1
            self.musicPlayer.volume = from + (level - from) * Float(step) / Float(steps)
            if step >= steps {
                timer.invalidate()
                self.fadeTimer = nil
                then?()
            }
        }
    }

    /// iOS stops the engine when the output changes (headphones, AirPlay), for a phone call, and when Texel leaves the
    /// screen. Each of those ends with a fresh look at what should be playing.
    private func observe() {
        let center = NotificationCenter.default
        func on(_ name: Notification.Name, object: Any? = nil, _ run: @escaping (MenuAudio, Notification) -> Void) {
            observers.append(center.addObserver(forName: name, object: object, queue: .main) { [weak self] note in
                guard let self else { return }
                run(self, note)
            })
        }
        on(.AVAudioEngineConfigurationChange, object: engine) { audio, _ in audio.restartAfterStop() }
        on(AVAudioSession.interruptionNotification) { audio, note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw.flatMap(AVAudioSession.InterruptionType.init(rawValue:)) == .ended { audio.restartAfterStop() }
        }
        on(AVAudioSession.silenceSecondaryAudioHintNotification) { audio, note in
            let raw = note.userInfo?[AVAudioSessionSilenceSecondaryAudioHintTypeKey] as? UInt
            audio.otherAudio = raw.flatMap(AVAudioSession.SilenceSecondaryAudioHintType.init(rawValue:)) == .begin
            audio.apply()
        }
        on(UIApplication.willResignActiveNotification) { audio, _ in
            audio.appActive = false
            audio.apply()
        }
        on(UIApplication.didBecomeActiveNotification) { audio, _ in
            audio.appActive = true
            audio.otherAudio = AVAudioSession.sharedInstance().isOtherAudioPlaying
            audio.restartAfterStop()
        }
    }

    /// The engine was stopped under the music: what was queued is gone, so the piece starts again.
    private func restartAfterStop() {
        if loaded != nil, !(engine.isRunning && musicPlayer.isPlaying) { unload() }
        apply()
    }

    // MARK: Engine

    /// Without music the engine only renders silence between interface sounds. It used to keep running for
    /// the rest of the launch, beside a game's own audio, costing an audio thread on every render cycle.
    /// Stop it two seconds after the last sound; the next sound starts it again.
    private func scheduleIdleStop() {
        idleGeneration += 1
        let generation = idleGeneration
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self, generation == self.idleGeneration, self.loaded == nil, self.policy.playing == nil,
                  self.engine.isRunning else { return }
            self.engine.pause()
        }
    }

    private func startIfNeeded() {
        if !configured { configure() }
        if !engine.isRunning { try? engine.start() }
    }

    private func configure() {
        let sampleRate = 44_100.0
        guard let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 2) else { return }
        let state = state
        let source = AVAudioSourceNode { _, _, frameCount, bufferList in
            let buffers = UnsafeMutableAudioBufferListPointer(bufferList)
            for frame in 0..<Int(frameCount) {
                var sample: Float = 0
                if state.blipRemaining > 0 {
                    let envelope = Float(state.blipRemaining) / Float(state.blipLength)
                    sample += sin(state.blipPhase) * envelope * envelope * 0.22 * state.sound
                    state.blipPhase += 2 * .pi * state.blipFrequency / Float(sampleRate)
                    state.blipRemaining -= 1
                }
                for buffer in buffers {
                    buffer.mData?.assumingMemoryBound(to: Float.self)[frame] = sample
                }
            }
            return noErr
        }

        engine.attach(source)
        engine.connect(source, to: engine.mainMixerNode, format: format)
        engine.attach(musicPlayer)
        engine.connect(musicPlayer, to: engine.mainMixerNode, format: nil)
        configured = true
    }
}
