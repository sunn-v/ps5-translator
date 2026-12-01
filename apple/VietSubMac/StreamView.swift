import SwiftUI
import VietSubKit

/// Nguồn hình cho cửa sổ stream: PS5 thật hoặc video quay sẵn (thử pipeline phụ đề không cần PS5).
enum StreamSource: Codable, Hashable {
    case ps5(hostID: String)
    case file(URL)
}

struct StreamView: View {
    let source: StreamSource
    @Environment(AppModel.self) private var model
    @State private var video = VideoLayerView()
    @State private var pipeline = SubtitlePipeline(profile: AppModel.profile)
    @State private var session: RemotePlaySession?
    @State private var status: String? = "Đang kết nối…"
    @State private var editingROI = false
    @AppStorage("tvMode") private var tvMode = false
    @State private var connectedOnce = false
    @State private var retries = 0

    var body: some View {
        VideoRepresentable(view: video)
            .overlay { SubtitleOverlay(pipeline: pipeline, editing: $editingROI) }
            .overlay {
                if let status {
                    Text(status).padding(12).background(.black.opacity(0.6), in: .rect(cornerRadius: 8))
                        .foregroundStyle(.white)
                }
            }
            .background(.black)
            .toolbar {
                Button(pipeline.screenMode ? "Tắt dịch màn hình" : "Dịch màn hình",
                       systemImage: "text.viewfinder") {
                    pipeline.screenMode.toggle()
                }
                .keyboardShortcut("t", modifiers: .command)
                .help("Dịch chữ trong điện thoại, tin nhắn, menu (⌘T); bấm lại để tắt")
                Toggle("Vùng phụ đề", systemImage: "rectangle.dashed", isOn: $editingROI)
                    .help("Kéo khung trùm lên dòng phụ đề của game")
                Toggle(pipeline.tvClients > 0 ? "Chế độ TV (\(pipeline.tvClients) TV)" : "Chế độ TV",
                       systemImage: "tv", isOn: $tvMode)
                    .help("Chơi trên TV: Mac tắt tiếng, không gửi tay cầm của Mac; phụ đề gửi sang app VietSub trên TV")
            }
            .onChange(of: tvMode) { session?.setTVMode(tvMode) }
            .subtitleTranslation(pipeline)
            .task {
                pipeline.startTV() // TV (app VietSub Android TV) tự tìm và nhận phụ đề khi đang stream
                await run()
            }
            .onDisappear {
                pipeline.stopTV()
                closeSession()
            }
    }

    /// Khung giải mã → hiển thị + quét phụ đề.
    private var onFrame: @Sendable (CVPixelBuffer) -> Void {
        let video = video, pipeline = pipeline
        return { frame in
            video.display(frame)
            pipeline.push(frame)
        }
    }

    private func run() async {
        let onFrame = onFrame
        switch source {
        case let .ps5(hostID):
            // Cửa sổ được khôi phục khi mở app có thể chạy trước lúc discovery thấy PS5: chờ tối đa 10 s.
            status = "Đang tìm PS5…"
            for _ in 0..<20 where model.host(id: hostID) == nil {
                try? await Task.sleep(for: .milliseconds(500))
            }
            status = "Đang kết nối…"
            connect(hostID: hostID, onFrame: onFrame)
        case let .file(url):
            status = nil
            do {
                try await Self.play(url, onFrame: onFrame)
                status = "Hết video"
            } catch is CancellationError {
            } catch {
                status = "\(error)"
            }
        }
    }

    /// nonisolated: closure đọc khung tạo ở đây không gắn main actor nên chuyển được sang luồng đọc video.
    private nonisolated static func play(_ url: URL, onFrame: @escaping @Sendable (CVPixelBuffer) -> Void) async throws {
        try await VideoFileReader.read(url, realtime: true) { frame, _ in onFrame(frame) }
    }

    private func connect(hostID: String, onFrame: @escaping @Sendable (CVPixelBuffer) -> Void) {
        guard session == nil else { return }
        guard let host = model.host(id: hostID), let reg = model.registration(for: host) else {
            status = "Không thấy PS5 trên mạng hoặc chưa ghép"
            return
        }
        do {
            let s = try RemotePlaySession(host: reg, address: host.address, onEvent: { event in
                Task { @MainActor in handle(event) }
            }, onFrame: onFrame)
            try s.start()
            s.setTVMode(tvMode)
            session = s
        } catch {
            status = "\(error)"
        }
    }

    private func handle(_ event: RemotePlaySession.Event) {
        switch event {
        case .connected:
            status = nil
            connectedOnce = true
        case .quit(let error):
            closeSession()
            // Lần kết nối đầu ngay sau khi mở app hay hỏng ("Session request connect failed: Network error"),
            // hoặc PS5 chưa nhả phiên cũ: chưa vào được lần nào thì thử lại vài lần thay vì bỏ cuộc.
            if !connectedOnce, retries < 3, case let .ps5(hostID) = source {
                retries += 1
                status = "Kết nối lại (\(retries)/3)…"
                Task {
                    try? await Task.sleep(for: .seconds(3))
                    connect(hostID: hostID, onFrame: onFrame)
                }
            } else {
                status = error ?? "Đã ngắt kết nối"
            }
        }
    }

    private func closeSession() {
        guard let s = session else { return }
        session = nil
        DispatchQueue.global().async { s.close() } // join luồng chiaki, đừng chặn main
    }
}

private struct VideoRepresentable: NSViewRepresentable {
    let view: VideoLayerView
    func makeNSView(context: Context) -> VideoLayerView { view }
    func updateNSView(_ nsView: VideoLayerView, context: Context) {}
}
