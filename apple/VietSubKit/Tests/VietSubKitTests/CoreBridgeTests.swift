import Foundation
import Testing
import VietSubKit

// Gọi Rust qua uniffi + C qua ChiakiLib, chứng minh cả hai xcframework link và chạy được.
@Test func versions() {
    #expect(Versions.core == "0.1.0")
    #expect(!Versions.chiakiPS5.isEmpty)
}

@Test func frameGateAndLineTracker() throws {
    let gate = FrameGate(threshold: 4.0)
    let frame = Data(repeating: 30, count: 640 * 120)
    #expect(try gate.push(luma: frame, width: 640, height: 120, stride: 640))
    #expect(try !gate.push(luma: frame, width: 640, height: 120, stride: 640))
    #expect(throws: FrameError.self) { try gate.push(luma: Data(count: 10), width: 640, height: 120, stride: 640) }

    let tracker = LineTracker(clearAfterMs: 500)
    #expect(tracker.pushOcr(text: "Jason: Let's go.", tsMs: 0, trusted: false) == nil) // lần đọc đầu chỉ là ứng viên
    #expect(tracker.isPending())
    #expect(tracker.pushOcr(text: "Jason: Let's go.", tsMs: 66, trusted: false) == .new(id: 1, en: "Jason: Let's go.", firstSeenMs: 0))
    #expect(tracker.pushOcr(text: "", tsMs: 100, trusted: false) == nil)
    #expect(tracker.tick(tsMs: 600) == .clear(id: 1))
}
