import AppKit
import AVFoundation
import Foundation

/// Rate-limits crossing feedback and scales haptic weight by entering wedge mass.
struct TumblerFeedbackGate: Equatable, Sendable {
    static let hapticCooldown: Double = 0.065
    static let audioCooldown: Double = 0.045
    static let heavyHapticMassThreshold: Double = 0.55

    enum HapticWeight: Equatable, Sendable {
        case light
        case heavy
    }

    struct Action: Equatable, Sendable {
        let haptic: HapticWeight?
        let audioMass: Double?
        let audioSpeed: Double
    }

    private var lastHapticTime: Double = -.infinity
    private var lastAudioTime: Double = -.infinity

    mutating func reset() {
        lastHapticTime = -.infinity
        lastAudioTime = -.infinity
    }

    /// Evaluates one or more crossings in a frame and returns at most one rate-limited haptic + audio trigger.
    /// Drops excess crossings without queuing them.
    mutating func evaluate(
        crossings: [DialFlywheel.SeamCrossing],
        at now: Double,
        soundEnabled: Bool
    ) -> Action {
        guard let strongest = crossings.max(by: { $0.enteringMass < $1.enteringMass }) else {
            return Action(haptic: nil, audioMass: nil, audioSpeed: 0)
        }
        let mass = RingsChartMotion.clamp(strongest.enteringMass)
        let speed = abs(strongest.speed)

        let haptic: HapticWeight?
        if now - lastHapticTime >= Self.hapticCooldown {
            lastHapticTime = now
            haptic = mass >= Self.heavyHapticMassThreshold ? .heavy : .light
        } else {
            haptic = nil
        }

        let audioMass: Double?
        if soundEnabled && (now - lastAudioTime >= Self.audioCooldown) {
            lastAudioTime = now
            audioMass = mass
        } else {
            audioMass = nil
        }

        return Action(haptic: haptic, audioMass: audioMass, audioSpeed: speed)
    }
}

/// Pure procedural brass safe-tumbler click synthesizer (zero audio asset files).
enum TumblerSoundEngine {
    static let defaultsKey = "dial_sound_enabled"
    static let defaultEnabled = true
    static let maxPeakAmplitude: Float = 0.135
    static let minSampleRate: Double = 8_000
    static let maxSampleRate: Double = 192_000

    /// Fundamental click frequency in Hz: crisp 2400 Hz watch-crown tick at `mass = 0`,
    /// dropping smoothly to a weighty 260 Hz machined brass thock at `mass = 1`.
    static func fundamentalFrequency(forMass mass: Double) -> Double {
        let m = RingsChartMotion.clamp(mass)
        return 2400.0 * pow(260.0 / 2400.0, m)
    }

    /// Exponential decay time constant in seconds (`4.5 ms` light tick -> `15.5 ms` heavy brass thock).
    static func decayConstant(forMass mass: Double) -> Double {
        let m = RingsChartMotion.clamp(mass)
        return 0.0045 + 0.011 * m
    }

    /// Generates a deterministic mono Float32 tumbler click buffer bounded within `[-maxPeakAmplitude, maxPeakAmplitude]`.
    static func synthesizeClick(mass: Double, speed: Double, sampleRate: Double) -> [Float] {
        guard sampleRate.isFinite, sampleRate >= minSampleRate, sampleRate <= maxSampleRate else {
            return []
        }
        let m = RingsChartMotion.clamp(mass)
        let s = RingsChartMotion.clamp(abs(speed) / 8.0)
        let f0 = fundamentalFrequency(forMass: m)
        let tau = decayConstant(forMass: m)
        let duration = 5.0 * tau
        let frameCount = max(Int((duration * sampleRate).rounded(.up)), 16)

        let attackTime = 0.00025
        let tailFadeTime = min(0.001, duration * 0.25)
        let strikerDecay = 0.00055 + 0.00045 * m
        let partialFreq = f0 * 2.17
        let subFreq = f0 * 0.52
        let partialGain = 0.32 * (1.0 - 0.35 * m)
        let subGain = m > 0.35 ? 0.30 * ((m - 0.35) / 0.65) : 0.0
        let strikerGain = 0.26 * (0.55 + 0.45 * s)
        // Subtle, refined loudness scaling with mass and spin speed.
        let targetGain = Double(maxPeakAmplitude) * (0.52 + 0.34 * m + 0.14 * s)

        // Deterministic PRNG for mechanical striker contact burst.
        var rngState: UInt64 = 0x9E37_79B9_7F4A_7C15 ^ UInt64((m * 10_000.0).rounded())

        var raw = [Double](repeating: 0, count: frameCount)
        var maxAbs = 0.0

        for i in 0..<frameCount {
            let t = Double(i) / sampleRate
            let attack = t < attackTime ? (t / attackTime) : 1.0
            let decay = exp(-t / tau)
            let timeRemaining = duration - t
            let tailFade: Double
            if timeRemaining <= 0 {
                tailFade = 0
            } else if timeRemaining < tailFadeTime {
                let u = timeRemaining / tailFadeTime
                tailFade = 0.5 - 0.5 * cos(.pi * u)
            } else {
                tailFade = 1.0
            }

            // Deterministic xorshift64* noise in [-1, 1] for crisp metal-on-metal initial transient.
            rngState ^= rngState >> 12
            rngState ^= rngState << 25
            rngState ^= rngState >> 27
            let uniform = Double(rngState &* 0x2545_F491_4F6C_DD1D) / Double(UInt64.max)
            let noise = uniform * 2.0 - 1.0

            let body = sin(2.0 * .pi * f0 * t)
            let metallic = sin(2.0 * .pi * partialFreq * t) * exp(-t / (tau * 0.55))
            let lowBody = sin(2.0 * .pi * subFreq * t) * exp(-t / (tau * 1.15))
            let striker = noise * exp(-t / strikerDecay)

            let sample = (body + partialGain * metallic + subGain * lowBody + strikerGain * striker)
                * attack * decay * tailFade
            raw[i] = sample
            let absVal = abs(sample)
            if absVal > maxAbs { maxAbs = absVal }
        }

        let norm = maxAbs > 1e-9 ? min(targetGain / maxAbs, Double(maxPeakAmplitude) / maxAbs) : 0
        var output = [Float](repeating: 0, count: frameCount)
        for i in 0..<frameCount {
            let scaled = Float(raw[i] * norm)
            output[i] = min(max(scaled, -maxPeakAmplitude), maxPeakAmplitude)
        }
        return output
    }
}

@MainActor
protocol TumblerAudioSink: AnyObject {
    /// Gets ready for a click that is likely to come.
    func prepare()
    func playClick(mass: Double, speed: Double)
    func stop()
    func resetFailureState()
}

@MainActor
final class NoopTumblerAudioSink: TumblerAudioSink {
    private(set) var playedClicks: [(mass: Double, speed: Double)] = []
    private(set) var stopCount = 0

    func prepare() {}

    func playClick(mass: Double, speed: Double) {
        playedClicks.append((mass: mass, speed: speed))
    }

    func stop() {
        stopCount += 1
    }

    func resetFailureState() {}
}

/// Plays clicks without ever holding up a frame: starting the audio hardware can take longer than
/// several frames, so all of it happens on its own queue. Never starts inside XCTest hosts.
@MainActor
final class AVTumblerAudioSink: TumblerAudioSink {
    private let player = TumblerClickPlayer()

    private static let isRunningTests =
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
            || ProcessInfo.processInfo.environment["SWIFT_TESTING_ENABLED"] != nil

    func prepare() {
        guard !Self.isRunningTests else { return }
        player.prepare()
    }

    func playClick(mass: Double, speed: Double) {
        guard !Self.isRunningTests else { return }
        player.play(mass: mass, speed: speed)
    }

    func stop() {
        player.stop()
    }

    func resetFailureState() {
        player.resetFailureState()
    }
}

/// Owns the audio engine. Its state is only touched on `queue`, which is what makes it sendable.
private final class TumblerClickPlayer: @unchecked Sendable {
    /// A click that would sound later than this after its seam is worse than none.
    private static let latestStart: Double = 0.09
    /// A running engine keeps the Mac awake, so it rests when the dial does.
    private static let idleTime: Double = 6

    private let queue = DispatchQueue(label: "DiskDial.tumbler-click", qos: .userInteractive)
    private var engine: AVAudioEngine?
    private var playerNode: AVAudioPlayerNode?
    private var monoFormat: AVAudioFormat?
    private var hasFailed = false
    private var idleWork: DispatchWorkItem?

    func prepare() {
        queue.async { [self] in
            guard !hasFailed, ensureStarted() else { return }
            restWhenIdle()
        }
    }

    func play(mass: Double, speed: Double) {
        let asked = ProcessInfo.processInfo.systemUptime
        queue.async { [self] in
            guard !hasFailed, ensureStarted(), let playerNode, let monoFormat else { return }
            restWhenIdle()
            guard ProcessInfo.processInfo.systemUptime - asked <= Self.latestStart else { return }

            let samples = TumblerSoundEngine.synthesizeClick(
                mass: mass,
                speed: speed,
                sampleRate: monoFormat.sampleRate
            )
            guard !samples.isEmpty,
                  let buffer = AVAudioPCMBuffer(
                      pcmFormat: monoFormat,
                      frameCapacity: AVAudioFrameCount(samples.count)
                  ),
                  let channelData = buffer.floatChannelData?[0]
            else { return }

            buffer.frameLength = AVAudioFrameCount(samples.count)
            samples.withUnsafeBufferPointer { src in
                guard let base = src.baseAddress else { return }
                channelData.update(from: base, count: samples.count)
            }

            if !playerNode.isPlaying {
                playerNode.play()
            }
            playerNode.scheduleBuffer(buffer, at: nil, options: .interrupts, completionHandler: nil)
        }
    }

    func stop() {
        queue.async { [self] in rest() }
    }

    func resetFailureState() {
        queue.async { [self] in hasFailed = false }
    }

    private func restWhenIdle() {
        idleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.rest() }
        idleWork = work
        queue.asyncAfter(deadline: .now() + Self.idleTime, execute: work)
    }

    private func rest() {
        idleWork?.cancel()
        idleWork = nil
        playerNode?.stop()
        engine?.pause()
    }

    private func ensureStarted() -> Bool {
        if let engine, engine.isRunning, playerNode != nil, monoFormat != nil {
            return true
        }
        let engine = self.engine ?? AVAudioEngine()
        let outputFormat = engine.outputNode.outputFormat(forBus: 0)
        guard outputFormat.channelCount > 0,
              outputFormat.sampleRate >= TumblerSoundEngine.minSampleRate,
              outputFormat.sampleRate <= TumblerSoundEngine.maxSampleRate,
              let format = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: outputFormat.sampleRate,
                  channels: 1,
                  interleaved: false
              )
        else {
            hasFailed = true
            return false
        }

        let node = self.playerNode ?? AVAudioPlayerNode()
        if self.playerNode == nil {
            engine.attach(node)
            engine.connect(node, to: engine.mainMixerNode, format: format)
        }
        do {
            try engine.start()
            self.engine = engine
            self.playerNode = node
            self.monoFormat = format
            return true
        } catch {
            hasFailed = true
            return false
        }
    }
}

@MainActor
final class TumblerFeedbackController {
    private let audioSink: TumblerAudioSink
    private let hapticPerformer: (TumblerFeedbackGate.HapticWeight) -> Void
    private var gate = TumblerFeedbackGate()

    init(
        audioSink: TumblerAudioSink = AVTumblerAudioSink(),
        hapticPerformer: @escaping (TumblerFeedbackGate.HapticWeight) -> Void = { weight in
            let pattern: NSHapticFeedbackManager.FeedbackPattern = weight == .heavy ? .levelChange : .alignment
            NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
        }
    ) {
        self.audioSink = audioSink
        self.hapticPerformer = hapticPerformer
    }

    func handle(crossings: [DialFlywheel.SeamCrossing], at now: Double, soundEnabled: Bool) {
        let action = gate.evaluate(crossings: crossings, at: now, soundEnabled: soundEnabled)
        if let haptic = action.haptic {
            hapticPerformer(haptic)
        }
        if let audioMass = action.audioMass {
            audioSink.playClick(mass: audioMass, speed: action.audioSpeed)
        }
    }

    func prepare(soundEnabled: Bool) {
        if soundEnabled { audioSink.prepare() }
    }

    func stopAudio() {
        audioSink.stop()
    }

    func onSoundToggleChanged(enabled: Bool) {
        if enabled {
            audioSink.resetFailureState()
        } else {
            audioSink.stop()
        }
    }

    func reset() {
        gate.reset()
        audioSink.stop()
    }
}
