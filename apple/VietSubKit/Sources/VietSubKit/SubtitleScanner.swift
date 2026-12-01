import CoreImage
import CoreVideo
import Foundation
import Vision

/// Vùng phụ đề, tỉ lệ 0..1 của khung hình, gốc trên-trái.
public struct SubtitleROI: Codable, Equatable, Sendable {
    public var x, y, w, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { (self.x, self.y, self.w, self.h) = (x, y, w, h) }
    /// Dải phụ đề kiểu GTA (giữa-dưới), như bản P0 Android.
    // shortcut: một ROI chung cho mọi game; hồ sơ theo game (gta6.yaml) làm ở M4.
    public static let gtaDefault = SubtitleROI(x: 0.10, y: 0.74, w: 0.80, h: 0.23)
}

public struct ScanResult: Sendable {
    public let event: LineEvent
    /// Thời điểm (giây): câu mới = khung đọc thấy lần đầu; Clear = khung hiện tại. Đồng hồ máy khi chạy thật, PTS khi bench.
    public let frameTime: Double
    public let ocrMs: Double
}

/// Khung hình → (15 Hz) luma vùng phụ đề → FrameGate → Vision OCR khi đổi → LineTracker → sự kiện câu.
public final class SubtitleScanner: @unchecked Sendable {
    /// 30 Hz: chờ nhịp quét tối đa 33 ms. OCR bận thì khung bị bỏ nên không tốn thêm khi nền chuyển động liên tục.
    public static let interval = 1.0 / 30

    private let gate = FrameGate(threshold: 4.0)
    private let tracker = LineTracker(clearAfterMs: 500)
    private let queue = DispatchQueue(label: "vietsub.scan", qos: .userInitiated)
    private let lock = NSLock()
    private var busy = false
    private var lastScan = -Double.infinity
    private var _roi: SubtitleROI
    private var _accurate = true
    private var _centerAligned = true
    private var _ignoreAllCaps = false
    private var _customWords: [String] = []
    private var _isKnownText: (@Sendable (String) -> Bool)?
    private var _ocrScale = 0.5 // bench: OCR p50 129→69 ms, vẫn 24/24 câu, chữ đúng bằng hoặc hơn
    private let ciContext = CIContext()
    private var scaled: CVPixelBuffer? // chỉ dùng trên luồng OCR
    private let onResult: @Sendable (ScanResult) -> Void

    public init(roi: SubtitleROI = .gtaDefault, onResult: @escaping @Sendable (ScanResult) -> Void = { _ in }) {
        _roi = roi
        self.onResult = onResult
    }

    public var roi: SubtitleROI {
        get { lock.withLock { _roi } }
        set { lock.withLock { _roi = newValue }; gate.reset() }
    }

    /// Phụ đề căn giữa (GTA): bỏ chữ lệch tâm. Tắt cho game căn trái (theo hồ sơ game).
    public var centerAligned: Bool {
        get { lock.withLock { _centerAligned } }
        set { lock.withLock { _centerAligned = newValue } }
    }

    /// Bỏ dòng viết hoa toàn bộ (theo hồ sơ game).
    public var ignoreAllCaps: Bool {
        get { lock.withLock { _ignoreAllCaps } }
        set { lock.withLock { _ignoreAllCaps = newValue } }
    }

    /// Tên riêng cho Vision nhận đúng ("Fleeca" thay vì "rieeca"); lấy từ hồ sơ game.
    public var customWords: [String] {
        get { lock.withLock { _customWords } }
        set { lock.withLock { _customWords = newValue } }
    }

    /// Chữ đã biết là thật (khớp kho câu) thì phát ngay ở lần đọc đầu, bỏ lần đọc xác nhận. Pipeline gán.
    public var isKnownText: (@Sendable (String) -> Bool)? {
        get { lock.withLock { _isKnownText } }
        set { lock.withLock { _isKnownText = newValue } }
    }

    /// < 1: cắt vùng phụ đề và thu nhỏ trước khi OCR (ít điểm ảnh → Vision nhanh hơn); so bằng tools/bench.
    public var ocrScale: Double {
        get { lock.withLock { _ocrScale } }
        set { lock.withLock { _ocrScale = newValue } }
    }

    /// Vision `.accurate` (chậm hơn, đúng hơn) hay `.fast`; so bằng tools/bench.
    public var accurate: Bool {
        get { lock.withLock { _accurate } }
        set { lock.withLock { _accurate = newValue } }
    }

    /// Có câu mới đọc được một lần, đang chờ lần đọc xác nhận: nên quét ngay khung kế tiếp, không chờ nhịp 15 Hz.
    public var isPending: Bool { tracker.isPending() }

    /// Gọi với mọi khung giải mã (bất kỳ luồng nào); tự giãn về 15 Hz và bỏ khung khi OCR còn bận.
    public func push(_ frame: CVPixelBuffer, time: Double) {
        let take = lock.withLock {
            guard !busy, time - lastScan >= Self.interval || isPending else { return false }
            busy = true
            lastScan = time
            return true
        }
        guard take else { return }
        nonisolated(unsafe) let frame = frame // chỉ đọc; VideoToolbox không ghi lại buffer đang được giữ
        queue.async { [self] in
            for r in process(frame, time: time) { onResult(r) }
            lock.withLock { busy = false }
        }
    }

    /// Xử lý đồng bộ một khung (bench gọi thẳng, không giãn nhịp).
    public func process(_ frame: CVPixelBuffer, time: Double) -> [ScanResult] {
        let ts = UInt64(max(0, time) * 1000)
        var out: [ScanResult] = []
        if let e = tracker.tick(tsMs: ts) { out.append(ScanResult(event: e, frameTime: time, ocrMs: 0)) }

        let roi = self.roi
        // Câu đang chờ lần đọc thứ hai thì OCR luôn, kể cả khi khung không đổi (phụ đề đứng yên trên nền tĩnh).
        let pending = tracker.isPending()
        guard let changed = gateChanged(frame, roi: roi), changed || pending else { return out }

        let start = DispatchTime.now()
        let text = recognize(frame, roi: roi)
        let ocrMs = Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6
        let trusted = !text.isEmpty && (isKnownText?(text) ?? false)
        if let e = tracker.pushOcr(text: text, tsMs: ts, trusted: trusted) {
            // Câu mới: mốc là lúc đọc thấy lần đầu, để total_ms tính cả lần đọc xác nhận.
            let since = if case let .new(_, _, firstSeenMs) = e { Double(firstSeenMs) / 1000 } else { time }
            out.append(ScanResult(event: e, frameTime: since, ocrMs: ocrMs))
        }
        return out
    }

    /// nil nếu khung không đọc được hoặc ROI quá nhỏ.
    private func gateChanged(_ frame: CVPixelBuffer, roi: SubtitleROI) -> Bool? {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        let planar = CVPixelBufferIsPlanar(frame)
        guard let base = planar ? CVPixelBufferGetBaseAddressOfPlane(frame, 0) : nil else { return nil }
        let W = CVPixelBufferGetWidthOfPlane(frame, 0), H = CVPixelBufferGetHeightOfPlane(frame, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
        let x = Int(roi.x * Double(W)), y = Int(roi.y * Double(H))
        let w = min(Int(roi.w * Double(W)), W - x), h = min(Int(roi.h * Double(H)), H - y)
        guard x >= 0, y >= 0, w >= 64, h >= 16 else { return nil }
        // Mặt Y của NV12 = luma; chỉ chép các hàng của ROI, không cần sắp lại cho khít.
        let luma = Data(bytes: base + y * stride + x, count: (h - 1) * stride + w)
        return try? gate.push(luma: luma, width: UInt32(w), height: UInt32(h), stride: UInt32(stride))
    }

    /// Lệch tâm tối đa của một dòng phụ đề, theo bề ngang ROI.
    static let maxCenterOffset = 0.12

    /// Phần lớn là chữ cái Latin (nguồn là tiếng Anh): bỏ dòng nhiều số/ký hiệu ("18 10) 5X")
    /// và chữ Kirin OCR đọc nhầm từ nền ("aва", "зво").
    static func looksLikeText(_ s: String) -> Bool {
        let visible = s.filter { !$0.isWhitespace }
        return visible.count >= 2 && visible.filter { $0.isLetter && $0.isASCII }.count * 10 >= visible.count * 6
    }

    /// Không có chữ thường nào (nhãn nút/menu kiểu "CLOSE", "MOVE", hay rác "LN SOR").
    /// Vùng phụ đề đã cắt + thu nhỏ theo `ocrScale` (GPU qua Core Image, dùng lại buffer); nil nếu không thu nhỏ.
    private func scaledROI(_ frame: CVPixelBuffer, roi: SubtitleROI) -> CVPixelBuffer? {
        let scale = ocrScale
        guard scale < 1 else { return nil }
        let W = Double(CVPixelBufferGetWidth(frame)), H = Double(CVPixelBufferGetHeight(frame))
        let crop = CGRect(x: roi.x * W, y: (1 - roi.y - roi.h) * H, width: roi.w * W, height: roi.h * H).integral
        let w = Int(crop.width * scale), h = Int(crop.height * scale)
        guard w >= 32, h >= 16 else { return nil }
        if scaled.map({ CVPixelBufferGetWidth($0) != w || CVPixelBufferGetHeight($0) != h }) ?? true {
            var pb: CVPixelBuffer?
            CVPixelBufferCreate(nil, w, h, kCVPixelFormatType_32BGRA,
                                [kCVPixelBufferIOSurfacePropertiesKey: [String: Any]()] as CFDictionary, &pb)
            scaled = pb
        }
        guard let scaled else { return nil }
        let img = CIImage(cvPixelBuffer: frame).cropped(to: crop)
            .transformed(by: CGAffineTransform(translationX: -crop.minX, y: -crop.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        ciContext.render(img, to: scaled)
        return scaled
    }

    static func isAllCaps(_ s: String) -> Bool {
        s.contains(where: \.isLetter) && !s.contains(where: \.isLowercase)
    }

    private func recognize(_ frame: CVPixelBuffer, roi: SubtitleROI) -> String {
        let req = VNRecognizeTextRequest()
        req.recognitionLevel = accurate ? .accurate : .fast
        req.recognitionLanguages = ["en-US"]
        // Bật: GTA thật hay đọc sai chữ đầu ("wnough", "uoes"); bench tổng hợp không lộ ra nên lần trước tắt nhầm.
        req.usesLanguageCorrection = true
        req.customWords = customWords
        // Vision: gốc dưới-trái. Ảnh thu nhỏ thì đã cắt đúng vùng nên toạ độ kết quả vẫn tính theo ROI.
        if let small = scaledROI(frame, roi: roi) {
            try? VNImageRequestHandler(cvPixelBuffer: small).perform([req])
        } else {
            req.regionOfInterest = CGRect(x: roi.x, y: 1 - roi.y - roi.h, width: roi.w, height: roi.h)
            try? VNImageRequestHandler(cvPixelBuffer: frame).perform([req])
        }
        // boundingBox tính theo ROI. Phụ đề căn giữa → bỏ chữ lệch tâm (biển hiệu, HUD, hoa văn nền)
        // và dòng phần lớn không phải chữ cái (OCR đọc nhầm nền thành "18 10) 5X").
        let centered = centerAligned, noCaps = ignoreAllCaps
        let lines = (req.results ?? [])
            .filter { !centered || abs($0.boundingBox.midX - 0.5) <= Self.maxCenterOffset }
            .sorted { $0.boundingBox.midY > $1.boundingBox.midY } // trên xuống dưới
            .compactMap { $0.topCandidates(1).first?.string }
            .filter { Self.looksLikeText($0) && !(noCaps && Self.isAllCaps($0)) }
        return lines.joined(separator: " ")
    }
}
