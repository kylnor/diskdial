import Foundation
import Testing
@testable import DiskDial

@Suite("Safe-tumbler procedural sound synthesis and feedback gating")
struct TumblerSoundTests {
    @Test("heavier byte mass lowers pitch and lengthens damped decay")
    func pitchAndDecayOrdering() {
        let lightFreq = TumblerSoundEngine.fundamentalFrequency(forMass: 0.05)
        let heavyFreq = TumblerSoundEngine.fundamentalFrequency(forMass: 0.95)
        #expect(lightFreq > heavyFreq * 4.0)

        let lightTau = TumblerSoundEngine.decayConstant(forMass: 0.05)
        let heavyTau = TumblerSoundEngine.decayConstant(forMass: 0.95)
        #expect(heavyTau > lightTau * 2.0)

        let lightBuf = TumblerSoundEngine.synthesizeClick(mass: 0.05, speed: 2.0, sampleRate: 48_000)
        let heavyBuf = TumblerSoundEngine.synthesizeClick(mass: 0.95, speed: 2.0, sampleRate: 48_000)
        #expect(!lightBuf.isEmpty)
        #expect(heavyBuf.count > lightBuf.count * 2)
    }

    @Test("synthesized click buffers are deterministic, finite, bounded, and fade cleanly to zero")
    func deterministicBoundedSamples() {
        let a = TumblerSoundEngine.synthesizeClick(mass: 0.72, speed: 4.5, sampleRate: 44_100)
        let b = TumblerSoundEngine.synthesizeClick(mass: 0.72, speed: 4.5, sampleRate: 44_100)
        #expect(a == b)
        #expect(!a.isEmpty)
        #expect(a.allSatisfy { $0.isFinite && abs($0) <= TumblerSoundEngine.maxPeakAmplitude + 1e-6 })
        #expect(abs(a.last ?? 1.0) < 1e-4)

        // Invalid sample rates fail safely with empty buffer.
        #expect(TumblerSoundEngine.synthesizeClick(mass: 0.5, speed: 2.0, sampleRate: 0).isEmpty)
        #expect(TumblerSoundEngine.synthesizeClick(mass: 0.5, speed: 2.0, sampleRate: -44_100).isEmpty)
        #expect(TumblerSoundEngine.synthesizeClick(mass: 0.5, speed: 2.0, sampleRate: .nan).isEmpty)
    }

    @Test("feedback gate scales haptic weight by mass and rate-limits rapid crossings without queuing")
    func feedbackGateCooldownsAndWeights() {
        let seam = RingsChartLayout.SeamDetent(
            targetRotation: 0.5,
            boundaryAngle: 1.0,
            positiveMass: 0.8,
            negativeMass: 0.1,
            wellRadius: 0.065
        )
        let heavyCrossing = DialFlywheel.SeamCrossing(seam: seam, direction: 1, enteringMass: 0.85, speed: 3.0)
        let lightCrossing = DialFlywheel.SeamCrossing(seam: seam, direction: -1, enteringMass: 0.15, speed: 3.0)

        var gate = TumblerFeedbackGate()

        // First crossing fires heavy haptic + audio.
        let first = gate.evaluate(crossings: [heavyCrossing], at: 1.000, soundEnabled: true)
        #expect(first.haptic == .heavy)
        #expect(first.audioMass != nil)

        // 20 ms later: both haptic (65ms) and audio (45ms) are suppressed.
        let suppressed = gate.evaluate(crossings: [lightCrossing], at: 1.020, soundEnabled: true)
        #expect(suppressed.haptic == nil)
        #expect(suppressed.audioMass == nil)

        // 50 ms after first: audio is eligible again, haptic still cooling down.
        let audioOnly = gate.evaluate(crossings: [lightCrossing], at: 1.050, soundEnabled: true)
        #expect(audioOnly.haptic == nil)
        #expect(audioOnly.audioMass != nil)

        // 75 ms after first: light haptic fires, audio muted when soundEnabled == false.
        let muted = gate.evaluate(crossings: [lightCrossing], at: 1.075, soundEnabled: false)
        #expect(muted.haptic == .light)
        #expect(muted.audioMass == nil)
    }

    @Test("feedback controller dispatches to injected sinks and stops audio immediately on mute")
    @MainActor
    func controllerUsesInjectedSinkAndRespectsMute() {
        let sink = NoopTumblerAudioSink()
        var haptics: [TumblerFeedbackGate.HapticWeight] = []
        let controller = TumblerFeedbackController(audioSink: sink) { haptics.append($0) }

        let seam = RingsChartLayout.SeamDetent(
            targetRotation: 0.5, boundaryAngle: 1.0,
            positiveMass: 0.9, negativeMass: 0.1, wellRadius: 0.065
        )
        let crossing = DialFlywheel.SeamCrossing(seam: seam, direction: 1, enteringMass: 0.9, speed: 4.0)

        controller.handle(crossings: [crossing], at: 2.0, soundEnabled: false)
        #expect(haptics == [.heavy])
        #expect(sink.playedClicks.isEmpty)

        controller.handle(crossings: [crossing], at: 2.2, soundEnabled: true)
        #expect(haptics == [.heavy, .heavy])
        #expect(sink.playedClicks.count == 1)

        controller.onSoundToggleChanged(enabled: false)
        #expect(sink.stopCount == 1)
    }
}
