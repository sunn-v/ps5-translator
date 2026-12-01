import AVFoundation

/// Đọc video quay sẵn thành CVPixelBuffer NV12 (cùng định dạng VideoToolbox ra khi stream PS5),
/// để chạy đúng pipeline phụ đề mà không cần PS5 (bench, xem thử trong app).
public enum VideoFileReader {
    /// `realtime`: chờ theo PTS như đang phát; không thì đọc nhanh nhất có thể. Dừng khi Task bị huỷ.
    public static func read(_ url: URL, realtime: Bool,
                            onFrame: (CVPixelBuffer, _ pts: Double) -> Void) async throws {
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw ChiakiError("Không có track video trong \(url.lastPathComponent)")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
        ])
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? ChiakiError("Không đọc được video") }
        defer { reader.cancelReading() }

        let clock = ContinuousClock()
        let start = clock.now
        while !Task.isCancelled, let sample = output.copyNextSampleBuffer() {
            guard let frame = CMSampleBufferGetImageBuffer(sample) else { continue }
            let pts = CMSampleBufferGetPresentationTimeStamp(sample).seconds
            if realtime { try await clock.sleep(until: start + .seconds(pts)) }
            onFrame(frame, pts)
        }
        if reader.status == .failed { throw reader.error ?? ChiakiError("Lỗi đọc video") }
    }
}
