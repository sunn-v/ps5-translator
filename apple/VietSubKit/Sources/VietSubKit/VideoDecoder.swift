import CoreMedia
import VideoToolbox

public enum VideoCodec: Sendable {
    case h264, hevc

    /// Loại NAL theo codec: tham số (VPS/SPS/PPS theo thứ tự format description cần), AUD, VCL.
    fileprivate var paramTypes: [UInt8] { self == .h264 ? [7, 8] : [32, 33, 34] }
    fileprivate var audType: UInt8 { self == .h264 ? 9 : 35 }
    fileprivate func type(of nal: UnsafeBufferPointer<UInt8>) -> UInt8 {
        self == .h264 ? nal[0] & 0x1F : (nal[0] >> 1) & 0x3F
    }
}

enum AnnexB {
    /// Tách NAL unit (không kèm mã bắt đầu 00 00 01 / 00 00 00 01), trỏ thẳng vào `buf`, không copy.
    static func nalUnits(_ buf: UnsafeBufferPointer<UInt8>) -> [UnsafeBufferPointer<UInt8>] {
        var starts: [Int] = []
        var i = 0
        while i + 2 < buf.count {
            if buf[i] == 0, buf[i + 1] == 0, buf[i + 2] == 1 {
                starts.append(i + 3)
                i += 3
            } else {
                i += 1
            }
        }
        var out: [UnsafeBufferPointer<UInt8>] = []
        for (k, s) in starts.enumerated() {
            var e = k + 1 < starts.count ? starts[k + 1] - 3 : buf.count
            while e > s, buf[e - 1] == 0 { e -= 1 } // số 0 đệm / byte đầu của mã 4 byte kế tiếp
            if e > s { out.append(UnsafeBufferPointer(rebasing: buf[s..<e])) }
        }
        return out
    }
}

/// Giải mã phần cứng H.264/HEVC Annex-B (đúng dạng chiaki trả về) → CVPixelBuffer NV12 trên IOSurface.
/// `decode` phải được gọi từ một luồng duy nhất (luồng video của chiaki); khung ra ở luồng của VideoToolbox.
public final class VideoDecoder: @unchecked Sendable {
    private let codec: VideoCodec
    private let onFrame: @Sendable (CVPixelBuffer) -> Void
    private let onError: @Sendable (OSStatus) -> Void

    // shortcut: giữ 1 bản mới nhất cho mỗi loại tham số (không theo id SPS/PPS); PS5 chỉ dùng 1 bộ.
    private var params: [UInt8: [UInt8]] = [:]
    private var paramsDirty = false
    private var format: CMVideoFormatDescription?
    private var session: VTDecompressionSession?

    /// `onError`: khung giải mã lỗi → nên xin keyframe (`chiaki_session_request_idr`).
    public init(codec: VideoCodec,
                onFrame: @escaping @Sendable (CVPixelBuffer) -> Void,
                onError: @escaping @Sendable (OSStatus) -> Void = { _ in }) {
        self.codec = codec
        self.onFrame = onFrame
        self.onError = onError
    }

    deinit {
        if let session { VTDecompressionSessionInvalidate(session) }
    }

    /// Trả false nếu chưa giải mã được (chưa có SPS/PPS, lỗi tạo session) → chiaki sẽ xin keyframe.
    @discardableResult
    public func decode(_ buf: UnsafeBufferPointer<UInt8>) -> Bool {
        var sample: [UInt8] = []
        var hasVCL = false
        for nal in AnnexB.nalUnits(buf) {
            let t = codec.type(of: nal)
            if codec.paramTypes.contains(t) {
                if params[t].map({ !$0.elementsEqual(nal) }) ?? true {
                    params[t] = Array(nal)
                    paramsDirty = true
                }
            } else if t != codec.audType {
                hasVCL = hasVCL || (codec == .h264 ? (1...5).contains(t) : t < 32)
                var len = UInt32(nal.count).bigEndian // Annex-B → AVCC/HVCC: độ dài 4 byte thay mã bắt đầu
                withUnsafeBytes(of: &len) { sample.append(contentsOf: $0) }
                sample.append(contentsOf: nal)
            }
        }
        if paramsDirty, !rebuildSession() { return false }
        guard hasVCL else { return true } // gói chỉ có tham số (chiaki gửi header riêng)
        guard let session, let format else { return false }

        var block: CMBlockBuffer?
        var sb: CMSampleBuffer?
        var size = sample.count
        guard CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: size,
                                                 blockAllocator: nil, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: size, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr, let block,
              CMBlockBufferReplaceDataBytes(with: sample, blockBuffer: block, offsetIntoDestination: 0,
                                            dataLength: size) == noErr,
              CMSampleBufferCreateReady(allocator: nil, dataBuffer: block, formatDescription: format,
                                        sampleCount: 1, sampleTimingEntryCount: 0, sampleTimingArray: nil,
                                        sampleSizeEntryCount: 1, sampleSizeArray: &size,
                                        sampleBufferOut: &sb) == noErr, let sb
        else { return false }

        let onFrame = onFrame, onError = onError
        let status = VTDecompressionSessionDecodeFrame(
            session, sampleBuffer: sb, flags: [._EnableAsynchronousDecompression], infoFlagsOut: nil
        ) { status, _, image, _, _ in
            if status == noErr, let image { onFrame(image) } else { onError(status) }
        }
        return status == noErr
    }

    /// Chờ các khung đang giải mã bất đồng bộ ra hết (dùng khi dừng/test).
    public func flush() {
        if let session { VTDecompressionSessionWaitForAsynchronousFrames(session) }
    }

    private func rebuildSession() -> Bool {
        let sets = codec.paramTypes.compactMap { params[$0] }
        guard sets.count == codec.paramTypes.count else { return true } // chờ đủ bộ tham số
        paramsDirty = false

        var fmt: CMVideoFormatDescription?
        let joined = sets.flatMap { $0 }
        let status = joined.withUnsafeBufferPointer { base -> OSStatus in
            var ptrs: [UnsafePointer<UInt8>] = []
            var offset = 0
            for s in sets { ptrs.append(base.baseAddress! + offset); offset += s.count }
            let sizes = sets.map(\.count)
            return codec == .h264
                ? CMVideoFormatDescriptionCreateFromH264ParameterSets(
                    allocator: nil, parameterSetCount: ptrs.count, parameterSetPointers: ptrs,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, formatDescriptionOut: &fmt)
                : CMVideoFormatDescriptionCreateFromHEVCParameterSets(
                    allocator: nil, parameterSetCount: ptrs.count, parameterSetPointers: ptrs,
                    parameterSetSizes: sizes, nalUnitHeaderLength: 4, extensions: nil, formatDescriptionOut: &fmt)
        }
        guard status == noErr, let fmt else { return false }
        format = fmt
        if let session, VTDecompressionSessionCanAcceptFormatDescription(session, formatDescription: fmt) {
            return true
        }
        if let session { VTDecompressionSessionInvalidate(session) }
        session = nil

        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, // NV12: mặt Y cho OCR
            kCVPixelBufferIOSurfacePropertiesKey: [CFString: Any](),
            kCVPixelBufferMetalCompatibilityKey: true,
        ]
        var newSession: VTDecompressionSession?
        guard VTDecompressionSessionCreate(allocator: nil, formatDescription: fmt, decoderSpecification: nil,
                                           imageBufferAttributes: attrs as CFDictionary, outputCallback: nil,
                                           decompressionSessionOut: &newSession) == noErr, let newSession
        else { return false }
        VTSessionSetProperty(newSession, key: kVTDecompressionPropertyKey_RealTime, value: kCFBooleanTrue)
        session = newSession
        return true
    }
}
