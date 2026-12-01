// bench <video> [--srt dap-an.srt] [--fast] [--scale 0.5] [--csv out.csv]
// Đo phần OCR của pipeline (khung có chữ → câu được nhận ra). Bản dịch T1 chỉ chạy trong app
// (macOS 15 chỉ cấp TranslationSession qua SwiftUI) nên độ trễ dịch xem ở metrics CSV của app.
import Foundation
import VietSubKit

var args = Array(CommandLine.arguments.dropFirst())
func flag(_ name: String) -> Bool {
    guard let i = args.firstIndex(of: name) else { return false }
    args.remove(at: i)
    return true
}
func option(_ name: String) -> String? {
    guard let i = args.firstIndex(of: name), i + 1 < args.count else { return nil }
    defer { args.removeSubrange(i...i + 1) }
    return args[i + 1]
}
let fast = flag("--fast")
let srtPath = option("--srt")
let csvPath = option("--csv")
let ocrScale = option("--scale").flatMap(Double.init)
guard let videoPath = args.first else {
    print("Cách dùng: bench <video> [--srt dap-an.srt] [--fast] [--csv out.csv]")
    exit(2)
}

struct Detected { let id: UInt64; let en: String; let pts: Double; let ocrMs: Double }
var detected: [Detected] = []
let scanner = SubtitleScanner()
scanner.accurate = !fast
if let ocrScale { scanner.ocrScale = ocrScale }
var lastScan = -Double.infinity
let wallStart = Date()
try await VideoFileReader.read(URL(fileURLWithPath: videoPath), realtime: false) { frame, pts in
    // nhịp quét 15 Hz như khi chạy thật; câu đang chờ xác nhận thì quét ngay khung kế tiếp
    guard pts - lastScan >= SubtitleScanner.interval || scanner.isPending else { return }
    lastScan = pts
    for r in scanner.process(frame, time: pts) {
        // pts = khung xác nhận (lần đọc thứ hai): câu chỉ được nhận ra khi OCR khung này xong.
        if case let .new(id, en, _) = r.event { detected.append(Detected(id: id, en: en, pts: pts, ocrMs: r.ocrMs)) }
    }
}
let wall = Date().timeIntervalSince(wallStart)

func pct(_ xs: [Double], _ p: Double) -> Double {
    guard !xs.isEmpty else { return .nan }
    let s = xs.sorted()
    return s[min(s.count - 1, Int(Double(s.count - 1) * p))]
}
let ms = { (x: Double) in String(format: "%.0f ms", x) }

print("Vision \(fast ? ".fast" : ".accurate") · ảnh x\(scanner.ocrScale) · \(detected.count) câu nhận ra · chạy \(String(format: "%.1f", wall)) s")
print("OCR mỗi câu mới: p50 \(ms(pct(detected.map(\.ocrMs), 0.5))), p95 \(ms(pct(detected.map(\.ocrMs), 0.95)))")

if let csvPath {
    var csv = "pts,ocr_ms,en\n"
    for d in detected { csv += String(format: "%.3f,%.1f,", d.pts, d.ocrMs) + "\"\(d.en.replacingOccurrences(of: "\"", with: "\"\""))\"\n" }
    try csv.write(toFile: csvPath, atomically: true, encoding: .utf8)
}

guard let srtPath else {
    for d in detected { print(String(format: "%7.2f s  %4.0f ms  ", d.pts, d.ocrMs) + d.en) }
    exit(0)
}

// ── Chấm theo đáp án ─────────────────────────────────────────────
struct Cue { let start: Double; let end: Double; let text: String }
func srtTime(_ s: Substring) -> Double {
    let p = s.trimmingCharacters(in: .whitespaces).split(whereSeparator: { ":,.".contains($0) }).compactMap { Double($0) }
    return p.count == 4 ? p[0] * 3600 + p[1] * 60 + p[2] + p[3] / 1000 : .nan
}
let cues: [Cue] = try String(contentsOfFile: srtPath, encoding: .utf8)
    .replacingOccurrences(of: "\r", with: "")
    .components(separatedBy: "\n\n")
    .compactMap { block in
        let lines = block.split(separator: "\n")
        guard lines.count >= 3, let arrow = lines[1].range(of: "-->") else { return nil }
        return Cue(start: srtTime(lines[1][..<arrow.lowerBound]), end: srtTime(lines[1][arrow.upperBound...]),
                   text: lines[2...].joined(separator: " "))
    }

let sameLine = 0.8
var used = Set<UInt64>()
var delays: [Double] = []
var missed: [Cue] = []
for cue in cues {
    // câu nhận ra đầu tiên trong lúc cue đang hiện (+1 nhịp quét cho khung cuối) mà giống đáp án
    let hit = detected.first {
        $0.pts >= cue.start - 0.05 && $0.pts <= cue.end + SubtitleScanner.interval
            && textSimilarity(a: $0.en, b: cue.text) >= sameLine
    }
    if let hit {
        used.insert(hit.id)
        delays.append((hit.pts - cue.start) * 1000 + hit.ocrMs)
    } else {
        missed.append(cue)
    }
}
let extra = detected.filter { !used.contains($0.id) }
let rate = Double(cues.count - missed.count) / Double(max(cues.count, 1))
print(String(format: "Bắt được %d/%d câu (%.1f%%)", cues.count - missed.count, cues.count, rate * 100))
print("Khung có chữ → nhận ra câu (chờ quét + OCR): p50 \(ms(pct(delays, 0.5))), p95 \(ms(pct(delays, 0.95)))")
for c in missed { print(String(format: "  ✗ sót %6.2f s  ", c.start) + c.text) }
for d in extra { print(String(format: "  ± thừa %6.2f s  ", d.pts) + d.en) }
exit(rate >= 0.95 ? 0 : 1) // tiêu chí M3: ≥ 95% câu được bắt
