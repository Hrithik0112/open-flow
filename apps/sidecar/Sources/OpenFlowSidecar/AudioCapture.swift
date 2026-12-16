import Foundation
import AVFoundation

final class AudioCapture {
    static let targetSampleRate: Double = 16000

    private let engine = AVAudioEngine()
    private var converter: AVAudioConverter?
    private let bufferLock = NSLock()
    private var buffer: [Float] = []
    private var levelCounter = 0
    private var maxFrames = 60 * Int(AudioCapture.targetSampleRate)
    private var isRunning = false
    var onLevels: ((Double) -> Void)?

    func setMaxSeconds(_ seconds: Int) {
        bufferLock.lock()
        defer { bufferLock.unlock() }
        maxFrames = min(max(1, seconds), 3600) * Int(Self.targetSampleRate)
        if buffer.count > maxFrames {
            buffer.removeLast(buffer.count - maxFrames)
        }
    }

    func start() throws {
        guard !isRunning else { return }
        let input = engine.inputNode
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let outputFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32,
                                               sampleRate: AudioCapture.targetSampleRate,
                                               channels: 1,
                                               interleaved: false) else {
            throw NSError(domain: "open-flow", code: 1, userInfo: [NSLocalizedDescriptionKey: "bad output format"])
        }
        guard let converter = AVAudioConverter(from: inputFormat, to: outputFormat) else {
            throw NSError(domain: "open-flow", code: 1, userInfo: [NSLocalizedDescriptionKey: "The microphone format is unsupported."])
        }
        self.converter = converter

        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { [weak self] (pcm, _) in
            self?.handleInput(pcm: pcm, outputFormat: outputFormat)
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            bufferLock.lock()
            buffer.removeAll()
            bufferLock.unlock()
            throw error
        }
        isRunning = true
    }

    func stopAndDrain() -> [Float] {
        guard isRunning else { return [] }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRunning = false
        bufferLock.lock()
        defer { bufferLock.unlock() }
        let drained = buffer
        buffer.removeAll(keepingCapacity: false)
        return drained
    }

    private func handleInput(pcm: AVAudioPCMBuffer, outputFormat: AVAudioFormat) {
        guard let converter else { return }
        let ratio = outputFormat.sampleRate / pcm.format.sampleRate
        let capacity = AVAudioFrameCount(Double(pcm.frameLength) * ratio + 1024)
        guard let out = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else { return }

        var error: NSError?
        var supplied = false
        let status = converter.convert(to: out, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return pcm
        }
        if status == .error || error != nil {
            Logger.error("converter error: \(error?.localizedDescription ?? "unknown")")
            return
        }

        if let data = out.floatChannelData?.pointee {
            let frames = Int(out.frameLength)
            let appended = UnsafeBufferPointer(start: data, count: frames)
            bufferLock.lock()
            buffer.append(contentsOf: appended.prefix(maxFrames - buffer.count))
            levelCounter = (levelCounter + 1) % 4
            let reportLevels = levelCounter == 0
            bufferLock.unlock()

            guard reportLevels else { return }
            var sum: Float = 0
            for v in appended { sum += v * v }
            let rms = frames > 0 ? sqrt(sum / Float(frames)) : 0
            onLevels?(Double(rms))
        }
    }
}
