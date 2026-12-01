#if os(macOS)
import AppKit
@preconcurrency import AVFoundation
import CoreMedia

/// NSView hiển thị CVPixelBuffer qua AVSampleBufferDisplayLayer (giữ tỉ lệ, hiện ngay không chờ đồng hồ).
// @unchecked Sendable: chỉ `display` chạy ngoài main, và nó chỉ đụng renderer (an toàn đa luồng).
public final class VideoLayerView: NSView, @unchecked Sendable {
    private let displayLayer = AVSampleBufferDisplayLayer()
    // Renderer cho phép enqueue từ luồng nền; giữ riêng để không phải nhảy về main mỗi khung.
    private nonisolated(unsafe) let renderer: AVSampleBufferVideoRenderer

    public override init(frame: NSRect) {
        renderer = displayLayer.sampleBufferRenderer
        super.init(frame: frame)
        wantsLayer = true
        layer = displayLayer
        displayLayer.videoGravity = .resizeAspect
        displayLayer.backgroundColor = NSColor.black.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) không dùng") }

    /// Gọi từ bất kỳ luồng nào (renderer của AVSampleBufferDisplayLayer an toàn đa luồng).
    public nonisolated func display(_ pixelBuffer: CVPixelBuffer) {
        var format: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreateForImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescriptionOut: &format)
        guard let format else { return }
        var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
        var sb: CMSampleBuffer?
        CMSampleBufferCreateReadyWithImageBuffer(allocator: nil, imageBuffer: pixelBuffer, formatDescription: format,
                                                 sampleTiming: &timing, sampleBufferOut: &sb)
        guard let sb else { return }
        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) as? [NSMutableDictionary] {
            attachments.first?[kCMSampleAttachmentKey_DisplayImmediately] = true
        }
        if renderer.status == .failed { renderer.flush() }
        renderer.enqueue(sb)
    }
}
#endif
