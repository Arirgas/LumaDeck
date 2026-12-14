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
}
