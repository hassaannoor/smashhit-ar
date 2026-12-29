// Spatial sound: every effect is played from its real position in the room, through an
// HRTF 3D mixer with distance attenuation and a little room reverb. The listener follows the phone.
// Sounds are the WAVs bundled from Sounds/ — files named "<group>_<n>.wav" form random-variant groups.

import AVFoundation
import QuartzCore
import simd

final class SoundEngine {
    private let engine = AVAudioEngine()
    private let env = AVAudioEnvironmentNode()
    private var groups: [String: [AVAudioPCMBuffer]] = [:]
    private var voices: [AVAudioPlayerNode] = []
    private var busyUntil: [CFTimeInterval] = []
    private var lastVariant: [String: Int] = [:]
    private var started = false

    /// Music: one looping track per stage, plus the title and danger tracks. Tracks are loaded when
    /// needed and only the audible ones play, so the rest cost neither memory nor processor time.
    private final class Deck {
        let player = AVAudioPlayerNode()
        var track: String?
        var buffer: AVAudioPCMBuffer?
        var level: Float = 0
    }
    private let musicMixer = AVAudioMixerNode()
    private let decks = (0..<4).map { _ in Deck() }
    private var loaded: [String: AVAudioPCMBuffer] = [:]
    private var loading = Set<String>()
    private var targets: [String: Float] = [:]
    private var upcoming: String?
    private var fadeRate: Float = 2.2
    private var paused = false
    private var interrupted = false

    init() {
        let session = AVAudioSession.sharedInstance()
        // .playback so the game is audible even with the silent switch on; mixes with the user's music.
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)

        loadSounds()
        guard let format = groups.values.first?.first?.format else { return }

        engine.attach(env)
        engine.connect(env, to: engine.mainMixerNode, format: nil)
        env.distanceAttenuationParameters.distanceAttenuationModel = .inverse
        env.distanceAttenuationParameters.referenceDistance = 1.5
        env.distanceAttenuationParameters.maximumDistance = 25
        env.distanceAttenuationParameters.rolloffFactor = 0.6
        env.reverbParameters.enable = true
        env.reverbParameters.loadFactoryReverbPreset(.mediumRoom)
        env.reverbParameters.level = -4

        for _ in 0..<18 {
            let p = AVAudioPlayerNode()
            engine.attach(p)
            engine.connect(p, to: env, format: format)   // mono input is required for 3D positioning
            p.renderingAlgorithm = .HRTF             // much lighter than HRTFHQ, still fully 3D
            p.sourceMode = .pointSource
            voices.append(p)
            busyUntil.append(0)
        }
        engine.attach(musicMixer)
        engine.connect(musicMixer, to: engine.mainMixerNode, format: nil)
        musicMixer.outputVolume = 0.55
        let stereo = AVAudioFormat(standardFormatWithSampleRate: 44100, channels: 2)
        for deck in decks {
            engine.attach(deck.player)
            engine.connect(deck.player, to: musicMixer, format: stereo)
        }
        start()
        load("danger")

        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine,
                                               queue: .main) { [weak self] _ in self?.restart() }
        NotificationCenter.default.addObserver(forName: AVAudioSession.interruptionNotification, object: nil,
                                               queue: .main) { [weak self] note in
            let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
            if raw == AVAudioSession.InterruptionType.ended.rawValue { self?.restart() }
        }
    }

    private func loadSounds() {
        let urls = Bundle.main.urls(forResourcesWithExtension: "wav", subdirectory: nil) ?? []
        for url in urls.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            guard let file = try? AVAudioFile(forReading: url),
                  let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                             frameCapacity: AVAudioFrameCount(file.length)),
                  (try? file.read(into: buf)) != nil else { continue }
            let name = url.deletingPathExtension().lastPathComponent
            let group = name.split(separator: "_").dropLast().joined(separator: "_")
            groups[group.isEmpty ? name : group, default: []].append(buf)
        }
    }

    private func start() {
        guard !voices.isEmpty else { return }
        do { try engine.start(); started = true } catch { started = false }
    }

    private func restart() {
        interrupted = paused         // a call while paused: rebuild when the player resumes
        guard !paused else { return }
        try? AVAudioSession.sharedInstance().setActive(true)
        if !engine.isRunning { start() }
        voices.forEach { $0.play() }
        decks.forEach { begin($0) }
    }

    // MARK: Pause

    /// Freezes everything, sounds included, exactly where it is.
    func pause() {
        paused = true
        engine.pause()
    }

    func resume() {
        paused = false
        if interrupted { restart() } else if !engine.isRunning { start() }
    }

    // MARK: Music

    /// Loads a track in the background so it can start without a hitch.
    func prepare(_ track: String) {
        upcoming = track
        load(track)
    }

    private func load(_ track: String) {
        guard loaded[track] == nil, loading.insert(track).inserted else { return }
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            var buffer: AVAudioPCMBuffer?
            if let url = Bundle.main.url(forResource: "music_\(track)", withExtension: "flac"),
               let file = try? AVAudioFile(forReading: url),
               let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)),
               (try? file.read(into: buf)) != nil { buffer = buf }
            DispatchQueue.main.async {
                // A track that failed stays in `loading`, so it is not retried every frame.
                guard let self = self, let buffer = buffer else { return }
                self.loading.remove(track)
                self.loaded[track] = buffer
            }
        }
    }

    /// Sets the tracks to drift towards, with their volumes. Tracks left out fade to silence.
    /// `rate` is how fast: 2 is a smooth cross-fade, 12 is close to a cut.
    func setMusic(_ mix: [String: Float], rate: Float = 2.2) { targets = mix; fadeRate = rate }

    /// Call every frame: starts, fades and stops tracks.
    func updateMusic(_ dt: Float) {
        guard started, engine.isRunning else { return }
        for (track, level) in targets where level > 0 && !decks.contains(where: { $0.track == track }) {
            guard let buffer = loaded[track] else { load(track); continue }
            guard let deck = decks.first(where: { $0.track == nil }) else { continue }
            deck.track = track
            deck.buffer = buffer
            deck.level = 0
            begin(deck)
        }
        for deck in decks {
            guard let track = deck.track else { continue }
            let target = targets[track] ?? 0
            if abs(deck.level - target) > 0.0005 {
                deck.level += (target - deck.level) * min(1, dt * fadeRate)
                deck.player.volume = deck.level
            }
            if target == 0 && deck.level < 0.003 {
                deck.player.stop()
                deck.track = nil
                deck.buffer = nil
                // The danger track must be ready at any moment; stage tracks can go.
                if track != "danger" && track != upcoming { loaded[track] = nil }
            }
        }
    }

    private func begin(_ deck: Deck) {
        guard let buffer = deck.buffer else { return }
        deck.player.stop()
        deck.player.volume = deck.level
        deck.player.scheduleBuffer(buffer, at: nil, options: .loops)
        deck.player.play()
    }

    /// Keep the listener's ears on the phone.
    func setListener(_ t: simd_float4x4) {
        guard started else { return }
        env.listenerPosition = AVAudio3DPoint(x: t.columns.3.x, y: t.columns.3.y, z: t.columns.3.z)
        let f = -t.columns.2, u = t.columns.1
        env.listenerVectorOrientation = AVAudio3DVectorOrientation(
            forward: AVAudio3DVector(x: f.x, y: f.y, z: f.z), up: AVAudio3DVector(x: u.x, y: u.y, z: u.z))
    }

    /// Plays a random variant of `group` at a world position. Low-priority sounds (`essential: false`)
    /// are dropped rather than cutting off another sound when every voice is busy.
    func play(_ group: String, at p: V3, volume: Float = 1, pitch: Float = 1,
              reverb: Float = 0.25, essential: Bool = true) {
        guard started, let bufs = groups[group], !bufs.isEmpty else { return }
        var variant = Int.random(in: 0..<bufs.count)
        if bufs.count > 1, variant == lastVariant[group] { variant = (variant + 1) % bufs.count }
        lastVariant[group] = variant
        let buf = bufs[variant]

        let now = CACurrentMediaTime()
        guard let idx = busyUntil.indices.min(by: { busyUntil[$0] < busyUntil[$1] }) else { return }
        if busyUntil[idx] > now && !essential { return }

        let rate = simd_clamp(pitch * Float.random(in: 0.95...1.05), 0.5, 2)
        let v = voices[idx]
        v.stop()
        v.position = AVAudio3DPoint(x: p.x, y: p.y, z: p.z)
        v.volume = simd_clamp(volume, 0, 1)
        v.rate = rate
        v.reverbBlend = reverb
        v.scheduleBuffer(buf, at: nil, options: .interrupts)
        v.play()
        busyUntil[idx] = now + Double(buf.frameLength) / buf.format.sampleRate / Double(rate)
    }
}
