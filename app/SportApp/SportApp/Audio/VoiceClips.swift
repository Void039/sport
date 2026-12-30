@preconcurrency import AVFoundation
import SportKernel

/// 预先生成并缓存的提示音。首次启动用系统语音合成一次，之后直接读文件，播报时不再合成。
final class VoiceClips: @unchecked Sendable {
    static let version = 1
    let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
    private let lock = NSLock()
    private var buffers: [VoiceToken: AVAudioPCMBuffer] = [:]

    static let spoken: [(VoiceToken, String)] =
        zip(0..., ["零", "一", "二", "三", "四", "五", "六", "七", "八", "九"]).map { (VoiceToken.digit($0), $1) } +
        [(.point, "点"), (.meanPrefix, "均速"), (.stopSet, "可以停了"), (.askEndSet, "这组结束了吗"), (.recordingStopped, "录制已停止")]

    subscript(_ t: VoiceToken) -> AVAudioPCMBuffer? {
        lock.lock(); defer { lock.unlock() }
        return buffers[t]
    }
    var isComplete: Bool {
        lock.lock(); defer { lock.unlock() }
        return VoiceClips.spoken.allSatisfy { buffers[$0.0] != nil }
    }
    private func store(_ b: AVAudioPCMBuffer, _ t: VoiceToken) { lock.lock(); buffers[t] = b; lock.unlock() }

    func prepare() async {
        if let tone = VoiceClips.tone(format) { store(tone, .lockLost) }
        let folder = URL.cachesDirectory.appending(path: "Voice\(VoiceClips.version)", directoryHint: .isDirectory)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for (i, item) in VoiceClips.spoken.enumerated() where self[item.0] == nil {
            let url = folder.appending(path: "\(i).caf")
            if let b = read(url) { store(b, item.0); continue }
            guard let raw = await synthesize(item.1), let b = trimmed(raw) else { continue }
            store(b, item.0)
            write(b, to: url)
        }
    }

    private func read(_ url: URL) -> AVAudioPCMBuffer? {
        guard let f = try? AVAudioFile(forReading: url), f.processingFormat == format, f.length > 0,
              let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(f.length)), (try? f.read(into: b)) != nil else { return nil }
        return b
    }
    private func write(_ b: AVAudioPCMBuffer, to url: URL) {
        guard let f = try? AVAudioFile(forWriting: url, settings: format.settings) else { return }
        try? f.write(from: b)
    }

    private func synthesize(_ text: String) async -> AVAudioPCMBuffer? {
        let u = AVSpeechUtterance(string: text)
        u.voice = AVSpeechSynthesisVoice(language: "zh-CN")
        u.rate = 0.56
        let synthesizer = AVSpeechSynthesizer(), sink = Sink(format: format)
        return await withCheckedContinuation { (c: CheckedContinuation<AVAudioPCMBuffer?, Never>) in
            sink.finish = { c.resume(returning: $0) }
            synthesizer.write(u) { buffer in
                withExtendedLifetime(synthesizer) { sink.receive(buffer as? AVAudioPCMBuffer) }
            }
            // 某些系统语音不可用时不会回调，给出上限避免一直等待。
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) { sink.complete() }
        }
    }

    /// 汇总合成器分段给出的音频并转成统一格式。
    private final class Sink: @unchecked Sendable {
        let format: AVAudioFormat
        var finish: ((AVAudioPCMBuffer?) -> Void)?
        private var samples: [Float] = []
        private var converter: AVAudioConverter?
        private let lock = NSLock()
        init(format: AVAudioFormat) { self.format = format }

        func receive(_ b: AVAudioPCMBuffer?) {
            guard let b, b.frameLength > 0 else { return complete() }
            lock.lock(); defer { lock.unlock() }
            if converter == nil { converter = AVAudioConverter(from: b.format, to: format) }
            let ratio = format.sampleRate / b.format.sampleRate
            guard let converter, let out = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(Double(b.frameLength) * ratio) + 64) else { return }
            var isUsed = false, error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if isUsed { status.pointee = .noDataNow; return nil }
                isUsed = true
                status.pointee = .haveData
                return b
            }
            if let p = out.floatChannelData?[0] { samples.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(out.frameLength))) }
        }

        func complete() {
            lock.lock()
            let done = finish
            finish = nil
            let all = samples
            lock.unlock()
            done?(all.isEmpty ? nil : VoiceClips.buffer(all, format))
        }
    }

    /// 去掉首尾静音，让数字连读不拖沓。
    private func trimmed(_ b: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let p = b.floatChannelData?[0] else { return nil }
        let x = Array(UnsafeBufferPointer(start: p, count: Int(b.frameLength)))
        guard let a = x.firstIndex(where: { abs($0) > 0.01 }), let z = x.lastIndex(where: { abs($0) > 0.01 }), z > a else { return nil }
        return VoiceClips.buffer(Array(x[max(0, a - 220)...min(x.count - 1, z + 660)]), format)
    }

    private static func buffer(_ x: [Float], _ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        guard let b = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(x.count)), let p = b.floatChannelData?[0] else { return nil }
        for (i, v) in x.enumerated() { p[i] = v }
        b.frameLength = AVAudioFrameCount(x.count)
        return b
    }

    /// 失锁告警：两声短促的提示音。
    private static func tone(_ format: AVAudioFormat) -> AVAudioPCMBuffer? {
        let rate = format.sampleRate, n = Int(rate * 0.28)
        let x = (0..<n).map { i -> Float in
            let t = Double(i) / rate, local = t.truncatingRemainder(dividingBy: 0.15)
            guard local < 0.09 else { return 0 }
            let envelope = min(local / 0.005, (0.09 - local) / 0.01, 1)
            return Float(0.6 * envelope * sin(2 * .pi * 1320 * t))
        }
        return buffer(x, format)
    }

    /// 把几段连成一段，中间留极短间隔。
    func joined(_ tokens: [VoiceToken]) -> AVAudioPCMBuffer? {
        let parts = tokens.compactMap { self[$0] }
        guard parts.count == tokens.count, !parts.isEmpty else { return nil }
        var x: [Float] = []
        for (i, b) in parts.enumerated() {
            guard let p = b.floatChannelData?[0] else { return nil }
            if i > 0 { x.append(contentsOf: repeatElement(0, count: 330)) }
            x.append(contentsOf: UnsafeBufferPointer(start: p, count: Int(b.frameLength)))
        }
        return VoiceClips.buffer(x, format)
    }
}
