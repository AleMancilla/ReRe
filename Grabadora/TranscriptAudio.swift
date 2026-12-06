import AVFoundation

/// All methods are called on the capture delegate's serial audio queue.
final class TranscriptAudio {
    private struct Packet {
        let samples: [Float]
        let seconds: TimeInterval
    }

    private let format: AVAudioFormat
    private let chunkSize: Int
    private let deliver: (AVAudioPCMBuffer, CMTime) -> Void
    private var origin: TimeInterval?
    private var waiting: [Packet] = []
    private var converters: [Bool: PCMConverter] = [:]
    private var chunks: [Int: [Float]] = [:]
    private var emittedUntil = 0
    private var latestFrame = 0
    private var finished = false

    init(sampleRate: Double, deliver: @escaping (AVAudioPCMBuffer, CMTime) -> Void) {
        format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1)!
        chunkSize = Int(sampleRate / 10)
        self.deliver = deliver
    }

    func videoStarted(at time: CMTime) {
        guard !finished, origin == nil, time.seconds.isFinite else { return }
        origin = time.seconds
        waiting.forEach(mix)
        waiting.removeAll()
        flush(through: latestFrame - 3 * chunkSize)
    }

    func append(_ sample: CMSampleBuffer, microphone: Bool) {
        let seconds = sample.presentationTimeStamp.seconds
        guard !finished, seconds.isFinite, let description = sample.formatDescription,
              let streamDescription = CMAudioFormatDescriptionGetStreamBasicDescription(description),
              let sourceFormat = AVAudioFormat(
                streamDescription: streamDescription,
                channelLayout: CMAudioFormatDescriptionGetChannelLayout(description, sizeOut: nil)
                    .map { AVAudioChannelLayout(layout: $0) }
              ),
              let input = AVAudioPCMBuffer(pcmFormat: sourceFormat,
                                           frameCapacity: AVAudioFrameCount(sample.numSamples)) else { return }
        input.frameLength = AVAudioFrameCount(sample.numSamples)
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(sample.numSamples),
                                                           into: input.mutableAudioBufferList) == noErr else { return }
        if converters[microphone]?.inputFormat != input.format {
            converters[microphone] = PCMConverter(from: input.format, to: format)
        }
        guard let mono = converters[microphone]?.convert(input), let data = mono.floatChannelData?[0] else { return }
        let packet = Packet(samples: Array(UnsafeBufferPointer(start: data, count: Int(mono.frameLength))),
                            seconds: seconds)
        if origin == nil {
            waiting.append(packet)
            // A static or temporarily unavailable display must not block speech input.
            if let first = waiting.first, seconds - first.seconds >= 0.3 || waiting.count >= 100 {
                videoStarted(at: CMTime(seconds: first.seconds, preferredTimescale: 1_000_000))
            }
        } else {
            mix(packet)
            flush(through: latestFrame - 3 * chunkSize)
        }
    }

    func finish() {
        guard !finished else { return }
        if let first = waiting.first {
            videoStarted(at: CMTime(seconds: first.seconds, preferredTimescale: 1_000_000))
        }
        flush(through: latestFrame, finishing: true)
        finished = true
    }

    private func mix(_ packet: Packet) {
        guard let origin else { return }
        let start = Int(((packet.seconds - origin) * format.sampleRate).rounded())
        var frame = max(start, emittedUntil)
        let end = start + packet.samples.count
        while frame < end {
            let chunk = frame / chunkSize
            let offset = frame % chunkSize
            let count = min(end - frame, chunkSize - offset)
            if chunks[chunk] == nil {
                chunks[chunk] = Array(repeating: 0, count: chunkSize)
            }
            for index in 0..<count {
                let value = packet.samples[frame - start + index]
                chunks[chunk]![offset + index] += value.isFinite ? value : 0
            }
            frame += count
        }
        latestFrame = max(latestFrame, end)
    }

    private func flush(through limit: Int, finishing: Bool = false) {
        for chunk in chunks.keys.sorted() {
            let start = chunk * chunkSize
            let end = finishing ? min(start + chunkSize, limit) : start + chunkSize
            guard end <= limit else { break }
            guard let samples = chunks.removeValue(forKey: chunk),
                  let buffer = AVAudioPCMBuffer(pcmFormat: format,
                                                frameCapacity: AVAudioFrameCount(end - start)),
                  let data = buffer.floatChannelData?[0] else { continue }
            buffer.frameLength = AVAudioFrameCount(end - start)
            for index in 0..<(end - start) {
                data[index] = min(1, max(-1, samples[index]))
            }
            emittedUntil = end
            deliver(buffer, CMTime(value: Int64(start), timescale: Int32(format.sampleRate)))
        }
    }
}

/// Reused per input format so sample-rate conversion preserves its filter state between packets.
final class PCMConverter {
    let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat
    private let converter: AVAudioConverter?

    init(from inputFormat: AVAudioFormat, to outputFormat: AVAudioFormat) {
        self.inputFormat = inputFormat
        self.outputFormat = outputFormat
        converter = inputFormat == outputFormat ? nil : AVAudioConverter(from: inputFormat, to: outputFormat)
        converter?.primeMethod = .none
    }

    func convert(_ input: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        if inputFormat == outputFormat { return input }
        guard let converter else { return nil }
        let capacity = ceil(Double(input.frameLength) * outputFormat.sampleRate / inputFormat.sampleRate) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: AVAudioFrameCount(capacity)) else {
            return nil
        }
        var consumed = false
        var error: NSError?
        _ = converter.convert(to: output, error: &error) { _, status in
            if consumed {
                status.pointee = .noDataNow
                return nil
            }
            consumed = true
            status.pointee = .haveData
            return input
        }
        return error == nil && output.frameLength > 0 ? output : nil
    }
}
