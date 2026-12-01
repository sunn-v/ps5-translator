@preconcurrency import AVFoundation
import Synchronization

/// Bộ đệm vòng PCM int16 xen kẽ, giữ độ trễ quanh `prime` mẫu:
/// chỉ phát khi đã đệm đủ `prime`, hụt thì đệm lại; dồn quá 2×prime thì bỏ phần cũ.
struct PCMRing {
    private var buf: [Int16]
    private var head = 0
    private(set) var count = 0
    private var primed = false
    let prime: Int

    /// `prime`, `capacity` phải là bội số của số kênh để không lệch kênh khi bỏ mẫu.
    init(prime: Int, capacity: Int) {
        self.prime = prime
        buf = [Int16](repeating: 0, count: max(capacity, 2 * prime))
    }

    mutating func push(_ samples: UnsafeBufferPointer<Int16>) {
        guard !buf.isEmpty else { return } // chưa configure
        for s in samples {
            if count == buf.count { drop(1) }
            buf[(head + count) % buf.count] = s
            count += 1
        }
        if count > 2 * prime { drop(count - prime) }
    }

    /// Trả số mẫu đã chép vào `out`; phần còn lại người gọi tự lấp im lặng.
    mutating func pop(into out: UnsafeMutableBufferPointer<Int16>) -> Int {
        if !primed {
            guard count >= prime else { return 0 }
            primed = true
        }
        let n = min(out.count, count)
        for i in 0..<n { out[i] = buf[(head + i) % buf.count] }
        drop(n)
        if n < out.count { primed = false } // hụt dữ liệu → đệm lại trước khi phát tiếp
        return n
    }

    private mutating func drop(_ n: Int) {
        head = (head + n) % buf.count
        count -= n
    }
}

/// Phát PCM của chiaki qua AVAudioEngine. `configure`/`push` gọi từ luồng chiaki.
final class AudioOutput: @unchecked Sendable {
    /// Độ trễ đệm mục tiêu (plan: ~40 ms).
    static let bufferSeconds = 0.04
    private static let maxFrames = 4096

    private let engine = AVAudioEngine()
    private var node: AVAudioSourceNode?
    // shortcut: khoá ngắn trong luồng render (chỉ chép vài nghìn mẫu); đổi sang ring lock-free nếu nghe rè.
    private let ring = Mutex(PCMRing(prime: 0, capacity: 0))
    private var scratch = UnsafeMutableBufferPointer<Int16>.allocate(capacity: 0)

    deinit {
        stop()
        scratch.deallocate()
    }

    func configure(channels: Int, rate: Double) {
        stop()
        guard channels > 0, rate > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: AVAudioChannelCount(channels))
        else { return }
        let prime = Int(rate * Self.bufferSeconds) * channels
        ring.withLock { $0 = PCMRing(prime: prime, capacity: 8 * prime) }
        scratch.deallocate()
        scratch = .allocate(capacity: Self.maxFrames * channels)

        let node = AVAudioSourceNode(format: format) { [unowned self] _, _, frameCount, abl in
            let frames = min(Int(frameCount), Self.maxFrames)
            let out = UnsafeMutableBufferPointer(rebasing: scratch[0..<frames * channels])
            let got = ring.withLock { $0.pop(into: out) }
            for i in got..<out.count { out[i] = 0 }
            for (ch, buffer) in UnsafeMutableAudioBufferListPointer(abl).enumerated() {
                let dst = buffer.mData!.assumingMemoryBound(to: Float.self)
                for f in 0..<Int(frameCount) {
                    dst[f] = f < frames ? Float(out[f * channels + ch]) / 32768 : 0
                }
            }
            return noErr
        }
        engine.attach(node)
        engine.connect(node, to: engine.mainMixerNode, format: format)
        self.node = node
        try? engine.start() // không có thiết bị ra thì vẫn chơi được, chỉ mất tiếng
    }

    var isRunning: Bool { engine.isRunning }

    /// Chế độ TV: tiếng đã ra loa TV qua HDMI, Mac im để khỏi vọng.
    func setMuted(_ muted: Bool) {
        engine.mainMixerNode.outputVolume = muted ? 0 : 1
    }

    func push(_ samples: UnsafeBufferPointer<Int16>) {
        ring.withLock { $0.push(samples) }
    }

    func stop() {
        engine.stop()
        if let node { engine.detach(node) }
        node = nil
    }
}
