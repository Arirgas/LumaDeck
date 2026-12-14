import CoreAudio
import SignalBridge
import XCTest
@testable import DeviceKit

/// No HAL device, process tap, permission request or device reconfiguration.
/// Feed synthetic PCM directly to the same C loop that the live IOProc uses.
final class AudioMixerTests: XCTestCase {
    private let flat = MixerSettings(volume: 1)

    private func render(
        _ samples: [Float], settings: MixerSettings, outputChannels: Int = 2,
        outputFrames: Int? = nil, change: MixerSettings? = nil
    ) throws -> [Float] {
        let engine = try XCTUnwrap(LDAudioCreate(48000, settings.controls))
        defer { XCTAssertEqual(LDAudioDestroy(engine), noErr) }
        settings.processing.apply(engine, volume: settings.volume)
        if let change { LDAudioAdjust(engine, change.controls) }
        var input = samples
        var output = [Float](repeating: .nan, count: outputChannels * (outputFrames ?? samples.count / 2))
        input.withUnsafeMutableBytes { source in
            output.withUnsafeMutableBytes { destination in
                var from = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: 2, mDataByteSize: UInt32(source.count), mData: source.baseAddress))
                var to = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(outputChannels), mDataByteSize: UInt32(destination.count),
                        mData: destination.baseAddress))
                XCTAssertTrue(LDAudioRender(engine, &from, &to))
            }
        }
        let measured = LDAudioPeak(engine)
        XCTAssertEqual(measured, output.map(abs).max() ?? 0, accuracy: 0.0001)
        XCTAssertEqual(LDAudioPeak(engine), 0)
        return output
    }

    @MainActor
    func testInactiveShortcutsDoNotStartAnEngineOrChangeSettings() {
        let mixer = AudioMixer()
        let previous = mixer.settings
        XCTAssertFalse(mixer.volumeUp())
        XCTAssertFalse(mixer.volumeDown())
        XCTAssertFalse(mixer.toggleMute())
        mixer.volume = 1
        mixer.isMuted = true
        XCTAssertFalse(mixer.isActive)
        XCTAssertEqual(mixer.settings, previous)
        var controls = MixerSettings(volume: 0.97, muted: true)
        controls.step(5)
        XCTAssertEqual(controls.volume, 1)
        controls.step(-5)
        XCTAssertEqual(controls.volume, 0.95)
        for _ in 0..<20 { controls.step(-5) }
        XCTAssertEqual(controls.volume, 0)
        XCTAssertTrue(controls.muted)
    }

    func testNeutralControlsAndMutedOutput() throws {
        let source: [Float] = [0.2, -0.5, 0.8, 0.25, 0.1, -0.1]
        XCTAssertEqual(try render(source, settings: flat), source)
        XCTAssertEqual(try render(source, settings: .init(volume: 0.5)), source.map { $0 * 0.5 })
        XCTAssertEqual(try render(source, settings: .init(muted: true)), Array(repeating: 0, count: source.count))
        XCTAssertEqual(try render(source, settings: .init(volume: 1, balance: -1)), [0.2, 0, 0.8, 0, 0.1, 0])
        XCTAssertEqual(try render(source, settings: .init(volume: 1, balance: 1)), [0, -0.5, 0, 0.25, 0, -0.1])
    }

    func testSurroundAndPartialBlocksAreSilencedOutsideStereo() throws {
        let result = try render([0.5, -0.5], settings: flat, outputChannels: 8, outputFrames: 2)
        XCTAssertEqual(result, [0.5, -0.5] + Array(repeating: 0, count: 14))
        let truncated = try render([0.5, -0.5, 0.8, 0.8], settings: flat, outputFrames: 1)
        XCTAssertEqual(truncated, [0.5, -0.5])
    }

    func testPlanarToInterleavedAndMissingInput() throws {
        let engine = try XCTUnwrap(LDAudioCreate(44100, flat.controls))
        defer { LDAudioDestroy(engine) }
        let planes = AudioBufferList.allocate(maximumBuffers: 2)
        defer { planes.unsafeMutablePointer.deallocate() }
        var left: [Float] = [0.25, 0.5, 0.75]
        var right: [Float] = [-0.75, -0.5, -0.25]
        var output = [Float](repeating: .nan, count: 6)
        left.withUnsafeMutableBytes { lhs in
            right.withUnsafeMutableBytes { rhs in
                output.withUnsafeMutableBytes { dst in
                    planes.unsafeMutablePointer.pointee.mNumberBuffers = 2
                    planes[0] = AudioBuffer(
                        mNumberChannels: 1, mDataByteSize: UInt32(lhs.count), mData: lhs.baseAddress)
                    planes[1] = AudioBuffer(
                        mNumberChannels: 1, mDataByteSize: UInt32(rhs.count), mData: rhs.baseAddress)
                    var to = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(
                            mNumberChannels: 2, mDataByteSize: UInt32(dst.count), mData: dst.baseAddress))
                    XCTAssertTrue(LDAudioRender(engine, planes.unsafeMutablePointer, &to))
                }
            }
        }
        XCTAssertEqual(output, [0.25, -0.75, 0.5, -0.5, 0.75, -0.25])
        output.withUnsafeMutableBytes { dst in
            var to = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 2, mDataByteSize: UInt32(dst.count), mData: dst.baseAddress))
            XCTAssertFalse(LDAudioRender(engine, nil, &to))
        }
        XCTAssertEqual(output, Array(repeating: 0, count: 6))
    }

    func testInvalidRateGainClippingAndNonfiniteSamples() throws {
        for rate in [Double.nan, .infinity, -1, 0, 8000, 500000] {
            XCTAssertNil(LDAudioCreate(rate, flat.controls))
        }
        let bad: [Float] = [.nan, -.infinity, .infinity, 0, 6, -6, 0.5, -0.5]
        let processed = try render(bad, settings: .init(volume: 5, bass: 18, mid: 18, treble: 18))
        XCTAssertEqual(Array(processed.prefix(6)), [0, 0, 0, 0, 1, -1])
        XCTAssertTrue(processed.allSatisfy { $0.isFinite && abs($0) <= 1 })
    }

    func testSmoothedMuteAndEQBandResponse() throws {
        let steady = [Float](repeating: 0.2, count: 8192)
        let ramp = try render(steady, settings: flat, change: .init(muted: true))
        XCTAssertGreaterThan(ramp[0], 0.19)
        XCTAssertLessThan(ramp[200], ramp[0])
        XCTAssertEqual(ramp.last, 0)
        func power(_ frequency: Double, _ config: MixerSettings) throws -> Double {
            let tone = (0..<4096).flatMap { index -> [Float] in
                let value = Float(0.1 * sin(2 * .pi * frequency * Double(index) / 48000))
                return [value, value]
            }
            return try render(tone, settings: config).suffix(4096).reduce(0) { $0 + Double($1 * $1) }
        }
        let bass = MixerSettings(volume: 1, bass: 6)
        let treble = MixerSettings(volume: 1, treble: 6)
        XCTAssertGreaterThan(try power(45, bass), try power(45, treble) * 2)
        XCTAssertGreaterThan(try power(12000, treble), try power(12000, bass) * 2)
    }

    func testChannelMatrixAndPolarity() throws {
        var state = flat
        state.processing.swap = true
        state.processing.negativeL = true
        let swapped = try render([0.75, 0.25], settings: state)
        XCTAssertEqual(swapped, [-0.25, 0.75])
        state.processing.negativeL = false
        state.processing.mono = true
        XCTAssertEqual(try render([0.75, 0.25], settings: state), [0.5, 0.5])
        state.processing.left = -6
        XCTAssertEqual(try render([0.75, 0.25], settings: state)[0], 0.25059, accuracy: 0.0001)
    }
    func testDynamicsAndSoftKnee() throws {
        var state = flat
        state.processing.gate = true
        XCTAssertEqual(try render([0.00001, 0.00001], settings: state), [0, 0])
        state.processing.gate = false; state.processing.soft = true
        let limited = try render([1, 0.5], settings: state)
        XCTAssertLessThan(limited[0], 1)
        XCTAssertGreaterThan(limited[0], 0.75)
        XCTAssertEqual(limited[1], 0.5)
        state.processing.compressor = true
        state.processing.threshold = -20
        let data = try render([Float](repeating: 0.8, count: 48000), settings: state)
        XCTAssertLessThan(try XCTUnwrap(data.last), 0.25)
    }
    func testBandCentersAndCutoffs() throws {
        func energy(_ frequency: Double, _ settings: MixerSettings) throws -> Double {
            let signal = (0..<9600).flatMap { index -> [Float] in
                let v = Float(0.05 * sin(2 * Double.pi * frequency * Double(index) / 48000))
                return [v, v]
            }
            return try render(signal, settings: settings).suffix(8192).reduce(0) { $0 + Double($1 * $1) }
        }
        for (i, f) in [31.25, 62.5, 125, 250, 500, 1000, 2000, 4000, 8000, 16000].enumerated() {
            var state = flat; state.processing.bands[i] = 6
            XCTAssertGreaterThan(try energy(f, state), try energy(f, flat) * 3)
        }
        var state = flat
        state.processing.highPass = true; state.processing.highHz = 200
        XCTAssertLessThan(try energy(40, state), try energy(40, flat) / 20)
        state.processing.lowPass = true; state.processing.lowHz = 2000
        XCTAssertLessThan(try energy(9000, state), try energy(9000, flat) / 20)
    }
}

extension AudioMixerTests {
    func testFinalBalanceFollowsPhysicalOutput() throws {
        var mono = MixerSettings(volume: 1, balance: -1)
        mono.processing.mono = true
        XCTAssertEqual(try render([0.75, 0.25], settings: mono), [0.5, 0])
        mono.processing.mono = false
        mono.processing.swap = true
        XCTAssertEqual(try render([0.75, 0.25], settings: mono), [0.25, 0])
    }
    func testMasterVolumeIsDownstreamOfCompressorAndGain() throws {
        var state = MixerSettings(volume: 1)
        state.processing.compressor = true
        state.processing.ratio = 20
        state.processing.threshold = -30
        let input = [Float](repeating: 0.8, count: 48000)
        let full = try XCTUnwrap(render(input, settings: state).last)
        XCTAssertGreaterThan(full, 0)
        state.volume = 0.1
        let quiet = try XCTUnwrap(render(input, settings: state).last)
        XCTAssertEqual(quiet, full * 0.1, accuracy: 0.0001)
        state.processing.compressor = false
        state.processing.gain = 6
        state.volume = 0.5
        let output = try render([0.75, 0.75], settings: state)
        XCTAssertEqual(output[0], 0.75 * 0.5 * pow(10.0, 0.3), accuracy: 0.0001)
    }
}
