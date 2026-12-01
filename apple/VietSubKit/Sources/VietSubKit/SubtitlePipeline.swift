import CoreVideo
import Foundation
import Observation
import QuartzCore
import SwiftUI
@preconcurrency import Translation // SDK macOS 15: TranslationSession chưa đánh dấu Sendable

/// Câu đang hiện: `vi` nil khi bản dịch chưa về (overlay chưa vẽ gì, game vẫn đang hiện tiếng Anh).
public struct Subtitle: Equatable, Sendable {
    public let id: UInt64
    public let en: String
    public var vi: String?
    /// 1 = dịch máy offline (Apple Translation), 2 = AI. Câu lấy từ kho giữ tier của bản đã lưu.
    public var tier: UInt8 = 0
}

/// Khối chữ trên màn hình đang hiện bản dịch (chế độ dịch màn hình).
public struct ScreenBlock: Identifiable, Equatable, Sendable {
    public var id: String { "\(en)@\(Int(rect.minX * 1000)),\(Int(rect.minY * 1000))" }
    public let rect: CGRect
    public let en: String
    public let lineHeight: Double
    public var vi: String?
}

/// Việc cho dịch máy (Apple Translation): một câu phụ đề hoặc các khối chữ của màn hình.
enum MachineJob: Sendable {
    case line(UInt64, String)
    case screen([String])
}

/// Khoá UserDefaults của phần dịch AI (màn Cài đặt).
public enum AISettings {
    public static let enabledKey = "aiEnabled"
    public static let modelKey = "aiModel"
}

/// OCR (SubtitleScanner) → T0 kho câu → T1 Apple Translation (hiện ngay) → T2 AI (thay chữ tại chỗ khi về).
@MainActor @Observable
public final class SubtitlePipeline {
    public private(set) var current: Subtitle? { didSet { publishSubtitle() } }
    public var roi: SubtitleROI {
        didSet {
            publishSubtitle()
            scanner.roi = roi
            screenScanner.exclude = roi
            if let data = try? JSONEncoder().encode(roi) { UserDefaults.standard.set(data, forKey: "subtitleROI") }
        }
    }
    /// Chế độ dịch màn hình (⌘T): OCR toàn khung, dịch từng khối chữ của điện thoại/menu, vẽ đè đúng chỗ.
    public var screenMode = false {
        didSet {
            screenScanner.active = screenMode
            if !screenMode { screenBlocks = [] }
        }
    }
    public private(set) var screenBlocks: [ScreenBlock] = [] { didSet { publishScreen() } }
    /// Số TV (app VietSub Android TV) đang nhận phụ đề.
    public private(set) var tvClients = 0
    @ObservationIgnored private var tvLink: TvLink?
    /// Lỗi dịch gần nhất (ví dụ chưa tải gói EN→VI, API key sai), hiện cho người dùng.
    public private(set) var translationError: String?

    public let scanner: SubtitleScanner
    public let screenScanner: ScreenScanner
    @ObservationIgnored private var screenVI: [String: String] = [:]
    @ObservationIgnored private var screenInFlight: Set<String> = []
    @ObservationIgnored private let profile: Profile?
    /// Băm prompt của hồ sơ: bản AI trong kho lưu kèm, hồ sơ đổi thì được dịch lại.
    @ObservationIgnored private let profileVersion: String
    @ObservationIgnored private let tm: Tm?
    @ObservationIgnored private let requests: AsyncStream<MachineJob>.Continuation
    @ObservationIgnored private let requestStream: AsyncStream<MachineJob>
    @ObservationIgnored private var frameTimes: [UInt64: (frame: Double, ocrMs: Double)] = [:]
    @ObservationIgnored private var history: [ContextLine] = []
    @ObservationIgnored private let metrics = MetricsLog()

    /// `profile`: hồ sơ game (ROI mặc định, kiểu căn phụ đề, prompt cho AI, file kho câu riêng).
    public init(profile: Profile? = nil) {
        let saved = UserDefaults.standard.data(forKey: "subtitleROI")
            .flatMap { try? JSONDecoder().decode(SubtitleROI.self, from: $0) }
        let roi = saved ?? profile.map { SubtitleROI(x: $0.roi.x, y: $0.roi.y, w: $0.roi.w, h: $0.roi.h) } ?? .gtaDefault
        self.roi = roi
        self.profile = profile
        profileVersion = profile.map { VietSubKit.profileVersion(profile: $0) } ?? ""
        tm = Self.openTM(id: profile?.id ?? "default")
        (requestStream, requests) = AsyncStream.makeStream() // không bỏ việc: khối màn hình đang chờ sẽ kẹt nếu bị bỏ
        let box = WeakBox()
        scanner = SubtitleScanner(roi: roi) { r in
            Task { @MainActor in box.pipeline?.handle(r) }
        }
        screenScanner = ScreenScanner { blocks in
            Task { @MainActor in box.pipeline?.handleScreen(blocks) }
        }
        screenScanner.exclude = roi
        screenScanner.customWords = profile.map { profileNames(profile: $0) } ?? []
        scanner.centerAligned = profile?.centerAligned ?? true
        scanner.ignoreAllCaps = profile?.ignoreAllCaps ?? false
        scanner.customWords = profile.map { profileNames(profile: $0) } ?? []
        // Câu đã có trong kho thì hiện ngay ở lần đọc đầu (chữ rác không bao giờ khớp kho).
        let tm = self.tm, version = profileVersion
        scanner.isKnownText = { text in (try? tm?.lookup(en: text, version: version)) != nil }
        box.pipeline = self
    }

    /// ~/Library/Application Support/VietSub/tm-<game>.sqlite — mỗi game một kho.
    private static func openTM(id: String) -> Tm? {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VietSub")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return try? Tm.open(path: dir.appendingPathComponent("tm-\(id).sqlite").path)
    }

    /// Gọi với mọi khung (bất kỳ luồng nào). `time` dùng CACurrentMediaTime() để metrics so được.
    public nonisolated func push(_ frame: CVPixelBuffer, time: Double = CACurrentMediaTime()) {
        scanner.push(frame, time: time)
        screenScanner.push(frame, time: time) // tự bỏ qua khi chế độ dịch màn hình đang tắt
    }

    /// Bắt đầu gửi phụ đề sang TV (Bonjour + WebSocket trong LAN). Gọi khi mở cửa sổ stream, không gọi trong init:
    /// SwiftUI có thể tạo pipeline rồi bỏ, mỗi lần như vậy sẽ quảng bá một dịch vụ thừa.
    public func startTV() {
        guard tvLink == nil else { return }
        let box = WeakBox()
        box.pipeline = self
        let link = TvLink { n in Task { @MainActor in box.pipeline?.tvClients = n } }
        try? link.start()
        tvLink = link
        publishSubtitle()
        publishScreen()
    }

    public func stopTV() {
        tvLink?.stop()
        tvLink = nil
        tvClients = 0
    }

    /// Câu đang hiện + kiểu chữ + vùng phụ đề (TV vẽ đúng chỗ phụ đề gốc trên hình HDMI). vi null = ẩn.
    private func publishSubtitle() {
        guard let tvLink else { return }
        let d = UserDefaults.standard
        tvLink.send(kind: "sub", [
            "id": current?.id ?? 0,
            "vi": current?.vi ?? NSNull(),
            "roi": ["x": roi.x, "y": roi.y, "w": roi.w, "h": roi.h],
            "font": d.object(forKey: SubtitleStyle.fontSizeKey) as? Double ?? 36,
            "bg": d.object(forKey: SubtitleStyle.backgroundKey) as? Double ?? 0.85,
            "offset": d.object(forKey: SubtitleStyle.offsetKey) as? Double ?? 0,
        ])
    }

    /// Các khối dịch màn hình đã có bản dịch (toạ độ tỉ lệ, gốc trên-trái); mảng rỗng = xoá.
    private func publishScreen() {
        tvLink?.send(kind: "screen", ["blocks": screenBlocks.compactMap { b in
            b.vi.map { ["x": b.rect.minX, "y": b.rect.minY, "w": b.rect.width, "h": b.rect.height, "lh": b.lineHeight, "vi": $0] }
        }])
    }

    /// Khối chữ đứng yên trên màn hình → hiện bản đã có (phiên này / kho câu), gửi dịch các khối còn thiếu một lần.
    private func handleScreen(_ blocks: [TextBlock]) {
        guard screenMode else { return }
        let ai = aiTranslator()
        var missing: [String] = []
        for b in blocks where screenVI[b.en] == nil && !screenInFlight.contains(b.en) {
            if let hit = try? tm?.lookup(en: b.en, version: profileVersion),
               Self.route(storeTier: hit.tier, aiAvailable: ai != nil) == .store {
                screenVI[b.en] = hit.vi
            } else if !missing.contains(b.en) {
                missing.append(b.en)
            }
        }
        screenBlocks = blocks.map { ScreenBlock(rect: $0.rect, en: $0.en, lineHeight: $0.lineHeight, vi: screenVI[$0.en]) }
        guard !missing.isEmpty else { return }
        screenInFlight.formUnion(missing)
        guard let ai else {
            requests.yield(.screen(missing))
            return
        }
        let provider = AIProvider.current
        Task {
            do {
                let vis = try await ai.translateScreen(items: missing)
                var fallback: [String] = []
                for (en, vi) in zip(missing, vis) {
                    if vi.isEmpty { fallback.append(en) } else { setScreen(en: en, vi: vi, tier: 2) }
                }
                if !fallback.isEmpty { requests.yield(.screen(fallback)) }
            } catch {
                translationError = "\(provider.displayName): \(error) — tạm dùng bản dịch máy"
                requests.yield(.screen(missing))
            }
        }
    }

    private func setScreen(en: String, vi: String?, tier: UInt8) {
        screenInFlight.remove(en)
        guard let vi, !vi.isEmpty else { return }
        screenVI[en] = vi
        try? tm?.insert(en: en, vi: vi, tier: tier, version: tier >= 2 ? profileVersion : "")
        screenBlocks = screenBlocks.map { b in
            var b = b
            if b.en == en { b.vi = vi }
            return b
        }
    }

    private func handle(_ r: ScanResult) {
        switch r.event {
        case let .new(id, en, _):
            current = Subtitle(id: id, en: en)
            frameTimes[id] = (r.frameTime, r.ocrMs)
            if frameTimes.count > 64 { frameTimes.removeValue(forKey: frameTimes.keys.min()!) }
            if let profile, let label = speakerLabel(line: en), !isKnownSpeaker(profile: profile, label: label) {
                ProfileStore.noteSpeaker(label, profileID: profile.id)
            }
            // Bật AI: chỉ hiện bản AI (kho câu bản AI đúng hồ sơ, hoặc gọi AI); bản máy chỉ dùng khi AI lỗi.
            // Tắt AI (hoặc chưa có key): kho câu rồi Apple Translation như cũ.
            let ai = aiTranslator()
            let start = CACurrentMediaTime()
            let hit = try? tm?.lookup(en: en, version: profileVersion)
            switch Self.route(storeTier: hit?.tier, aiAvailable: ai != nil) {
            case .store:
                deliver(id: id, en: en, vi: hit!.vi, tier: hit!.tier, source: 0, ms: (CACurrentMediaTime() - start) * 1000)
            case .ai:
                requestAI(id: id, en: en, ai: ai!)
            case .machine:
                requests.yield(.line(id, en))
            }
        case let .clear(id):
            if current?.id == id { current = nil }
        }
    }

    /// Chạy trong `.translationTask` (macOS 15 chỉ cấp TranslationSession qua SwiftUI): phục vụ tuần tự từng câu.
    /// nonisolated: TranslationSession không Sendable nên phải ở yên một chỗ, chỉ nhảy về main để cập nhật UI.
    fileprivate nonisolated func serve(_ session: TranslationSession) async {
        do {
            try await session.prepareTranslation() // lần đầu: hỏi tải gói EN→VI
            await setError(nil)
        } catch {
            await setError("Chưa có gói dịch Anh→Việt: \(error.localizedDescription)")
        }
        for await job in requestStream {
            switch job {
            case let .line(id, en):
                let start = CACurrentMediaTime()
                do {
                    let vi = try await session.translate(en).targetText
                    await deliverT1(id: id, en: en, vi: vi, ms: (CACurrentMediaTime() - start) * 1000)
                    await clearMachineError()
                } catch {
                    await setError("Dịch lỗi: \(error.localizedDescription)")
                }
            case let .screen(items):
                for en in items {
                    let vi = try? await session.translate(en).targetText
                    await setScreen(en: en, vi: vi, tier: 1)
                }
            }
        }
    }

    private func setError(_ message: String?) { translationError = message }

    /// Bản máy chạy được thì xoá lỗi của chính nó, nhưng giữ lỗi AI (đang rơi về bản máy vì AI hỏng).
    private func clearMachineError() {
        if aiTranslator() == nil { translationError = nil }
    }

    private func deliverT1(id: UInt64, en: String, vi: String, ms: Double) {
        deliver(id: id, en: en, vi: vi, tier: 1, source: 1, ms: ms)
        try? tm?.insert(en: en, vi: vi, tier: 1, version: "") // bản máy không phụ thuộc hồ sơ
    }

    nonisolated enum Route: Equatable { case store, ai, machine }

    /// Câu mới đi đâu. Bật AI: chỉ dùng kho câu khi có bản AI đúng hồ sơ (tier 2), còn lại gọi AI.
    /// Tắt AI: kho câu (bất kỳ tier) rồi tới bản máy.
    nonisolated static func route(storeTier: UInt8?, aiAvailable: Bool) -> Route {
        if let t = storeTier, t >= 2 || !aiAvailable { return .store }
        return aiAvailable ? .ai : .machine
    }

    /// Bộ dịch AI nếu đang bật và có key; nil = dùng bản máy.
    private func aiTranslator() -> AITranslator? {
        guard UserDefaults.standard.bool(forKey: AISettings.enabledKey), let profile else { return nil }
        return AIProvider.current.translator(profile: profile)
    }

    /// Gọi AI; về thì hiện (nếu câu vẫn đang hiện) và lưu kho. Lỗi/bị từ chối thì rơi về bản máy cho câu này
    /// để không bị trống phụ đề.
    private func requestAI(id: UInt64, en: String, ai: AITranslator) {
        let provider = AIProvider.current
        let context = Array(history.suffix(6).filter { $0.en != en })
        Task {
            do {
                let out = try await ai.translate(line: en, context: context)
                deliver(id: id, en: en, vi: out.vi, tier: 2, source: 2, ms: out.totalMs, firstTokenMs: out.firstTokenMs)
                translationError = nil
                try? tm?.insert(en: en, vi: out.vi, tier: 2, version: profileVersion)
            } catch {
                translationError = "\(provider.displayName): \(error) — tạm dùng bản dịch máy"
                requests.yield(.line(id, en))
            }
        }
    }

    /// `source`: 0 = kho câu, 1 = Apple Translation, 2 = AI (ghi vào metrics).
    private func deliver(id: UInt64, en: String, vi: String, tier: UInt8, source: Int, ms: Double, firstTokenMs: Double = 0) {
        if current?.id == id, tier >= current?.tier ?? 0 { // câu đã đổi thì bỏ; bản tốt hơn mới được thay
            current?.vi = vi
            current?.tier = tier
        }
        if history.last?.en == en { history[history.count - 1].vi = vi } else { history.append(ContextLine(en: en, vi: vi)) }
        if history.count > 12 { history.removeFirst(history.count - 12) }
        if let t = frameTimes[id] {
            metrics.write(id: id, source: source, ocrMs: t.ocrMs, translateMs: ms, firstTokenMs: firstTokenMs,
                          totalMs: (CACurrentMediaTime() - t.frame) * 1000, en: en, vi: vi)
        }
    }

    @MainActor private final class WeakBox { weak var pipeline: SubtitlePipeline? }
}

extension View {
    /// Gắn vào view đang hiện stream để pipeline có TranslationSession EN→VI.
    public func subtitleTranslation(_ pipeline: SubtitlePipeline) -> some View {
        translationTask(.init(source: Locale.Language(identifier: "en"), target: Locale.Language(identifier: "vi"))) {
            await pipeline.serve($0)
        }
    }
}

/// Mỗi câu một dòng CSV: ~/Library/Logs/VietSub/metrics-<thời điểm>.csv (tạo khi có câu đầu tiên).
/// source: 0 = kho câu, 1 = Apple Translation, 2 = AI. total_ms = khung có chữ được quét → bản dịch sẵn sàng hiện.
final class MetricsLog {
    private var handle: FileHandle?

    deinit { try? handle?.close() }

    func write(id: UInt64, source: Int, ocrMs: Double, translateMs: Double, firstTokenMs: Double, totalMs: Double,
               en: String, vi: String) {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        let line = String(format: "%.3f,%llu,%d,%.1f,%.1f,%.1f,%.1f,", Date().timeIntervalSince1970, id, source,
                          ocrMs, translateMs, firstTokenMs, totalMs) + q(en) + "," + q(vi) + "\n"
        if handle == nil { handle = Self.open() }
        handle?.write(Data(line.utf8))
    }

    private static func open() -> FileHandle? {
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/VietSub")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let fmt = DateFormatter()
        fmt.dateFormat = "yyyyMMdd-HHmmss"
        let url = dir.appendingPathComponent("metrics-\(fmt.string(from: Date())).csv")
        FileManager.default.createFile(atPath: url.path, contents: Data("time,line_id,source,ocr_ms,translate_ms,first_token_ms,total_ms,en,vi\n".utf8))
        let h = try? FileHandle(forWritingTo: url)
        h?.seekToEndOfFile()
        return h
    }
}
