import ChiakiLib
import GameController
import Testing
@testable import VietSubKit

private func pop(_ ring: inout PCMRing, _ n: Int) -> [Int16] {
    var out = [Int16](repeating: -1, count: n)
    let got = out.withUnsafeMutableBufferPointer { ring.pop(into: $0) }
    return Array(out[0..<got])
}

private func push(_ ring: inout PCMRing, _ samples: [Int16]) {
    samples.withUnsafeBufferPointer { ring.push($0) }
}

@Test func ringWaitsForPrimeThenPlaysInOrder() {
    var ring = PCMRing(prime: 4, capacity: 32)
    push(&ring, [1, 2, 3])
    #expect(pop(&ring, 2).isEmpty) // chưa đủ 4 mẫu
    push(&ring, [4, 5])
    #expect(pop(&ring, 2) == [1, 2])
    #expect(pop(&ring, 2) == [3, 4])
}

@Test func ringRePrimesAfterUnderrun() {
    var ring = PCMRing(prime: 4, capacity: 32)
    push(&ring, [1, 2, 3, 4])
    #expect(pop(&ring, 6) == [1, 2, 3, 4]) // hụt → đệm lại
    push(&ring, [5, 6])
    #expect(pop(&ring, 2).isEmpty)
    push(&ring, [7, 8])
    #expect(pop(&ring, 4) == [5, 6, 7, 8])
}

@Test func ringCapsLatencyByDroppingOldest() {
    var ring = PCMRing(prime: 4, capacity: 32)
    push(&ring, Array(1...10)) // > 2×prime → giữ 4 mẫu mới nhất
    #expect(ring.count == 4)
    #expect(pop(&ring, 4) == [7, 8, 9, 10])
}

@Test func gamepadMapsButtonsSticksTriggers() throws {
    let pad = try #require(GCController.withExtendedGamepad().extendedGamepad)
    pad.buttonA.setValue(1)
    pad.buttonY.setValue(1)
    pad.dpad.setValueForXAxis(0, yAxis: 1) // dpad ảo chỉ nhận giá trị qua trục
    pad.rightShoulder.setValue(1)
    pad.buttonMenu.setValue(1)
    pad.leftTrigger.setValue(1)
    pad.rightTrigger.setValue(0.5)
    pad.leftThumbstick.setValueForXAxis(1, yAxis: 1) // phải + lên
    var s = ChiakiControllerState()
    GamepadInput.apply(pad, to: &s)

    let expected = CHIAKI_CONTROLLER_BUTTON_CROSS.rawValue | CHIAKI_CONTROLLER_BUTTON_PYRAMID.rawValue
        | CHIAKI_CONTROLLER_BUTTON_DPAD_UP.rawValue | CHIAKI_CONTROLLER_BUTTON_R1.rawValue
        | CHIAKI_CONTROLLER_BUTTON_OPTIONS.rawValue
    #expect(s.buttons == expected)
    #expect(s.l2_state == 255)
    #expect(s.r2_state == 128)
    #expect(s.left_x == 32767)
    #expect(s.left_y == -32767) // chiaki: lên là âm
    #expect(s.right_x == 0 && s.right_y == 0)
}

// Chạy render block thật ~0,3 s với tiếng im lặng (không phát ra loa), bắt lỗi crash trong luồng âm thanh.
@Test func audioOutputRendersWithoutCrashing() async throws {
    let audio = AudioOutput()
    audio.configure(channels: 2, rate: 48_000)
    try #require(audio.isRunning, "không có thiết bị âm thanh ra")
    let silence = [Int16](repeating: 0, count: 960) // 10 ms stereo, như một khung Opus của PS5
    for _ in 0..<30 {
        silence.withUnsafeBufferPointer { audio.push($0) }
        try await Task.sleep(for: .milliseconds(10))
    }
    audio.stop()
    #expect(!audio.isRunning)
}

// Dòng OCR thật ghi được từ GTA (metrics 01/12): rác phải bị loại, thoại phải giữ.
@Test func ocrLineFiltersMatchRealGTAJunk() {
    for junk in ["aва", "зво", "18 10) 5X"] { #expect(!SubtitleScanner.looksLikeText(junk), "\(junk)") }
    for caps in ["I.N", "CLOSE", "MOVE", "INKOA2T", "LN SOR", "NUUSLY BY AL CRY"] { #expect(SubtitleScanner.isAllCaps(caps), "\(caps)") }
    for line in ["Sup? Find any cool trash?", "Jason: We need to go.", "Fleeca, Laguna Lane"] {
        #expect(SubtitleScanner.looksLikeText(line) && !SubtitleScanner.isAllCaps(line), "\(line)")
    }
}

// Bố cục kiểu màn điện thoại GTA (toạ độ tỉ lệ, gốc trên-trái): tiêu đề + đoạn 2 dòng + nút ở xa.
@Test func screenLinesGroupIntoBlocks() {
    let h = 0.02
    let lines: [(rect: CGRect, text: String)] = [
        (CGRect(x: 0.42, y: 0.30, width: 0.12, height: h), "Strength Workout"),
        (CGRect(x: 0.42, y: 0.40, width: 0.14, height: h), "Workout complete."),
        (CGRect(x: 0.42, y: 0.425, width: 0.12, height: h), "Rest and recover."),
        (CGRect(x: 0.80, y: 0.41, width: 0.05, height: h), "SELECT"),       // cùng hàng nhưng xa → khối riêng
        (CGRect(x: 0.42, y: 0.60, width: 0.12, height: h * 1.8), "Cardio"),  // cỡ chữ khác, xa → khối riêng
    ]
    let blocks = ScreenScanner.group(lines)
    #expect(blocks.map(\.en) == ["Strength Workout", "Workout complete. Rest and recover.", "SELECT", "Cardio"])
    #expect(abs(blocks[1].rect.height - (0.425 + h - 0.40)) < 1e-9)
}

@Test func screenBlocksMustRepeatToBeStable() {
    let a = TextBlock(rect: CGRect(x: 0.4, y: 0.4, width: 0.2, height: 0.04), en: "Workout complete. Rest and recover.", lineHeight: 0.02)
    let a2 = TextBlock(rect: a.rect.offsetBy(dx: 0.003, dy: 0), en: "Workout complete. Rest and recover", lineHeight: 0.02)
    let moved = TextBlock(rect: a.rect.offsetBy(dx: 0, dy: 0.2), en: a.en, lineHeight: 0.02)
    #expect(ScreenScanner.stable([a2], previous: [a]) == [a2])   // OCR rung nhẹ vẫn là cùng khối
    #expect(ScreenScanner.stable([moved], previous: [a]).isEmpty) // chỗ khác = chưa đứng yên
    #expect(ScreenScanner.stable([a], previous: []).isEmpty)
}
