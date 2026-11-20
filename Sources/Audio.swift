// Spatial sound: every effect is played from its real position in the room, through an
// HRTF 3D mixer with distance attenuation and a little room reverb. The listener follows the phone.
// Sounds are the WAVs bundled from Sounds/ — files named "<group>_<n>.wav" form random-variant groups.

import AVFoundation
import simd

final class SoundEngine {
    private let engine = AVAudioEngine()
    private let env = AVAudioEnvironmentNode()
    private var groups: [String: [AVAudioPCMBuffer]] = [:]
    private var voices: [AVAudioPlayerNode] = []
    private var busyUntil: [CFTimeInterval] = []
    private var lastVariant: [String: Int] = [:]
    private var started = false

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

        for _ in 0..<28 {
            let p = AVAudioPlayerNode()
            engine.attach(p)
            engine.connect(p, to: env, format: format)   // mono input is required for 3D positioning
            p.renderingAlgorithm = .HRTFHQ
            p.sourceMode = .pointSource
            voices.append(p)
            busyUntil.append(0)
        }
        start()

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
        try? AVAudioSession.sharedInstance().setActive(true)
        if !engine.isRunning { start() }
        voices.forEach { $0.play() }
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
