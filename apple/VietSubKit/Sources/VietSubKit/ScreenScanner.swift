import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// Khối chữ trên màn hình (tin nhắn, mục menu): toạ độ tỉ lệ 0..1 của khung hình, gốc trên-trái.
public struct TextBlock: Equatable, Sendable {
    public let rect: CGRect
    public let en: String
    /// Chiều cao một dòng (tỉ lệ khung hình) để chọn cỡ chữ khi vẽ bản dịch.
    public let lineHeight: Double
}

/// Chế độ dịch màn hình (điện thoại, menu): OCR toàn khung ~2,5 lần/giây, gom các dòng sát nhau thành khối,
/// chỉ phát những khối đọc ra giống nhau ở hai lần quét liên tiếp — đo "đứng yên" theo chữ chứ không theo hình,
/// vì nền game phía sau điện thoại vẫn chuyển động.
public final class ScreenScanner: @unchecked Sendable {
    static let interval = 0.4

    private let queue = DispatchQueue(label: "vietsub.screen", qos: .userInitiated)
    private let lock = NSLock()
    private var busy = false
    private var lastScan = -Double.infinity
    private var _active = false
    private var _customWords: [String] = []
    private var _exclude: SubtitleROI?
    private var previous: [TextBlock] = [] // chỉ dùng trên `queue`
    private let onBlocks: @Sendable ([TextBlock]) -> Void

    public init(onBlocks: @escaping @Sendable ([TextBlock]) -> Void) {
        self.onBlocks = onBlocks
    }

    public var active: Bool {
        get { lock.withLock { _active } }
        set {
            lock.withLock { _active = newValue }
            if !newValue { queue.async { self.previous = [] } }
        }
    }

    /// Tên riêng cho Vision đọc đúng (từ hồ sơ game).
    public var customWords: [String] {
        get { lock.withLock { _customWords } }
        set { lock.withLock { _customWords = newValue } }
    }

    /// Vùng phụ đề (pipeline phụ đề lo): bỏ các dòng căn giữa nằm trong vùng này.
    public var exclude: SubtitleROI? {
        get { lock.withLock { _exclude } }
        set { lock.withLock { _exclude = newValue } }
    }

    public func push(_ frame: CVPixelBuffer, time: Double) {
        let take = lock.withLock {
            guard _active, !busy, time - lastScan >= Self.interval else { return false }
            busy = true
            lastScan = time
            return true
        }
        guard take else { return }
        nonisolated(unsafe) let frame = frame // chỉ đọc; VideoToolbox không ghi lại buffer đang được giữ
        queue.async { [self] in
            let blocks = Self.group(recognize(frame))
            let stable = Self.stable(blocks, previous: previous)
            previous = blocks
            if active { onBlocks(stable) }
            lock.withLock { busy = false }
        }
    }

    /// Các dòng chữ (gốc trên-trái), đã bỏ dòng phụ đề và dòng không giống chữ.
    private func recognize(_ frame: CVPixelBuffer) -> [(rect: CGRect, text: String)] {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = .accurate // chữ menu/điện thoại nhỏ: đọc nguyên khung, không thu nhỏ
        req.recognitionLanguages = ["en-US"]
        req.usesLanguageCorrection = true
        req.customWords = customWords
        try? VNImageRequestHandler(cvPixelBuffer: frame).perform([req])
        let ex = exclude
        return (req.results ?? []).compactMap { obs in
            guard let text = obs.topCandidates(1).first?.string, SubtitleScanner.looksLikeText(text) else { return nil }
            let b = obs.boundingBox
            let rect = CGRect(x: b.minX, y: 1 - b.maxY, width: b.width, height: b.height)
            if let ex, rect.midY >= ex.y, rect.midY <= ex.y + ex.h,
               abs(rect.midX - (ex.x + ex.w / 2)) <= SubtitleScanner.maxCenterOffset * ex.w { return nil }
            return (rect, text)
        }
    }

    /// Gom dòng thành khối: dòng kế ngay bên dưới (khe < 0,8 chiều cao dòng), cùng cỡ chữ, thẳng lề trái
    /// hoặc chồng nhau theo chiều ngang → cùng một khối (đoạn tin nhắn nhiều dòng, mô tả trong menu).
    static func group(_ lines: [(rect: CGRect, text: String)]) -> [TextBlock] {
        struct Acc { var rect: CGRect; var text: String; var lastH: CGFloat; var lastMinX: CGFloat; var h: CGFloat }
        var blocks: [Acc] = []
        let sorted = lines.sorted { ($0.rect.minY, $0.rect.minX) < ($1.rect.minY, $1.rect.minX) }
        for l in sorted {
            let h = l.rect.height
            let match = blocks.lastIndex { b in
                let gap = l.rect.minY - b.rect.maxY
                let sameSize = max(h, b.lastH) / max(min(h, b.lastH), 0.0001) < 1.5
                let overlapX = min(l.rect.maxX, b.rect.maxX) - max(l.rect.minX, b.rect.minX)
                let aligned = abs(l.rect.minX - b.lastMinX) < 1.5 * h || overlapX > 0.5 * min(l.rect.width, b.rect.width)
                return gap > -0.3 * h && gap < 0.8 * h && sameSize && aligned
            }
            if let i = match {
                blocks[i].rect = blocks[i].rect.union(l.rect)
                blocks[i].text += " " + l.text
                blocks[i].lastH = h
                blocks[i].lastMinX = l.rect.minX
            } else {
                blocks.append(Acc(rect: l.rect, text: l.text, lastH: h, lastMinX: l.rect.minX, h: h))
            }
        }
        return blocks.map { TextBlock(rect: $0.rect, en: $0.text, lineHeight: $0.h) }
    }

    /// Khối có ở cả lần quét trước (chữ gần giống, cùng chỗ) = đứng yên đủ lâu để dịch.
    static func stable(_ blocks: [TextBlock], previous: [TextBlock]) -> [TextBlock] {
        blocks.filter { b in
            previous.contains { p in
                abs(p.rect.midX - b.rect.midX) < 0.02 && abs(p.rect.midY - b.rect.midY) < 0.02
                    && (p.en == b.en || textSimilarity(a: p.en, b: b.en) >= 0.9)
            }
        }
    }
}
