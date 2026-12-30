import AudioToolbox
import Foundation

/// Decodes the monitor stream with Core Audio's IMA ADPCM decoder (`kAudioFormatDVIIntelIMA`).
///
/// Each packet carries one WAV-style IMA block: predictor (Int16 LE), step index, a spare byte,
/// then 160 bytes of 4-bit codes, 16 kHz mono. Core Audio's decoder only accepts its standard
/// block sizes (256 bytes worked; 164 is refused with `'fmt?'`), so each block is padded to 256
/// bytes and the 321 frames that come from the real 164 bytes are kept. Frame 0 is the header's
/// predictor; the device's own 320 samples are frames 1-320. That matched an independent IMA
/// decoder bit for bit on 50 blocks of `soak1_0E0C.log` (the self-check repeats the comparison).
final class MonitorDecoder {
    static let samplesPerBlock = 320
    static let sampleRate = 16_000.0
    static let blockBytes = 164
    private static let paddedBytes: UInt32 = 256
    private static let paddedFrames: UInt32 = 505

    private let converter: AudioConverterRef
    private var input = [UInt8](repeating: 0, count: Int(MonitorDecoder.paddedBytes))
    private var output = [Int16](repeating: 0, count: Int(MonitorDecoder.paddedFrames))
    private var packetDescription = AudioStreamPacketDescription(mStartOffset: 0, mVariableFramesInPacket: 0,
                                                                  mDataByteSize: MonitorDecoder.paddedBytes)
    private var inputUsed = false

    init() {
        var source = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate, mFormatID: kAudioFormatDVIIntelIMA, mFormatFlags: 0,
            mBytesPerPacket: Self.paddedBytes, mFramesPerPacket: Self.paddedFrames, mBytesPerFrame: 0,
            mChannelsPerFrame: 1, mBitsPerChannel: 0, mReserved: 0)
        var pcm = AudioStreamBasicDescription(
            mSampleRate: Self.sampleRate, mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
            mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2, mChannelsPerFrame: 1, mBitsPerChannel: 16,
            mReserved: 0)
        var made: AudioConverterRef?
        let status = AudioConverterNew(&source, &pcm, &made)
        guard status == noErr, let made else { fatalError("Core Audio has no IMA ADPCM decoder (OSStatus \(status))") }
        converter = made
    }

    deinit { AudioConverterDispose(converter) }

    /// The block's 320 samples.
    func decode(_ block: ArraySlice<UInt8>) -> [Int16] {
        precondition(block.count == Self.blockBytes)
        input.replaceSubrange(0..<Self.blockBytes, with: block)
        for i in Self.blockBytes..<input.count { input[i] = 0 }
        inputUsed = false
        AudioConverterReset(converter)
        var frames = Self.paddedFrames
        let status = output.withUnsafeMutableBytes { out -> OSStatus in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: 1, mDataByteSize: UInt32(out.count), mData: out.baseAddress))
            return AudioConverterFillComplexBuffer(converter, { _, packets, data, description, context in
                let me = Unmanaged<MonitorDecoder>.fromOpaque(context!).takeUnretainedValue()
                if me.inputUsed {
                    packets.pointee = 0
                    return noErr
                }
                me.inputUsed = true
                packets.pointee = 1
                me.input.withUnsafeMutableBytes { data.pointee.mBuffers.mData = $0.baseAddress }
                data.pointee.mBuffers.mDataByteSize = MonitorDecoder.paddedBytes
                if let description {
                    withUnsafeMutablePointer(to: &me.packetDescription) { description.pointee = $0 }
                }
                return noErr
            }, Unmanaged.passUnretained(self).toOpaque(), &frames, &list, nil)
        }
        precondition(status == noErr && frames == Self.paddedFrames, "IMA decode failed: \(status), \(frames) frames")
        return Array(output[1...Self.samplesPerBlock])
    }
}
