import CoreVideo
import Foundation
import Synchronization
import Testing
@testable import VietSubKit

/// Cắt luồng Annex-B thành từng frame như chiaki giao: tham số đi kèm frame VCL ngay sau nó.
private func accessUnits(_ data: Data, codec: VideoCodec) -> [Data] {
    data.withUnsafeBytes { raw in
        let buf = raw.bindMemory(to: UInt8.self)
        var units: [Data] = []
        var cur = Data()
        for nal in AnnexB.nalUnits(buf) {
            cur.append(contentsOf: [0, 0, 0, 1])
            cur.append(contentsOf: nal)
            let t = codec == .h264 ? nal[0] & 0x1F : (nal[0] >> 1) & 0x3F
            if codec == .h264 ? (1...5).contains(t) : t < 32 {
                units.append(cur)
                cur = Data()
            }
        }
        return units
    }
}

private func decodeFixture(_ name: String, codec: VideoCodec) throws -> (frames: Int, size: CGSize) {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    let units = accessUnits(try Data(contentsOf: url), codec: codec)
    #expect(units.count == 10)
    let out = Mutex((frames: 0, size: CGSize.zero))
    let decoder = VideoDecoder(codec: codec, onFrame: { pb in
        out.withLock { $0 = ($0.frames + 1, CGSize(width: CVPixelBufferGetWidth(pb), height: CVPixelBufferGetHeight(pb))) }
    }, onError: { status in Issue.record("decode error \(status)") })
    for u in units {
        #expect(u.withUnsafeBytes { decoder.decode($0.bindMemory(to: UInt8.self)) })
    }
    decoder.flush()
    return out.withLock { $0 }
}

@Test func decodesH264() throws {
    let r = try decodeFixture("testsrc.h264", codec: .h264)
    #expect(r.frames == 10)
    #expect(r.size == CGSize(width: 320, height: 180))
}

@Test func decodesHEVC() throws {
    let r = try decodeFixture("testsrc.h265", codec: .hevc)
    #expect(r.frames == 10)
    #expect(r.size == CGSize(width: 320, height: 180))
}

@Test func frameBeforeParameterSetsAsksForKeyframe() {
    let decoder = VideoDecoder(codec: .h264, onFrame: { _ in })
    let pFrame: [UInt8] = [0, 0, 0, 1, 0x41, 0x9A, 0x00, 0x10]
    #expect(pFrame.withUnsafeBufferPointer { decoder.decode($0) } == false)
}

@Test func splitsStartCodesOfBothLengths() {
    let bytes: [UInt8] = [0, 0, 0, 1, 0x67, 1, 2, 0, 0, 1, 0x68, 3, 0, 0, 0, 0, 1, 0x65, 4]
    let nals = bytes.withUnsafeBufferPointer { AnnexB.nalUnits($0).map(Array.init) }
    #expect(nals == [[0x67, 1, 2], [0x68, 3], [0x65, 4]])
}
