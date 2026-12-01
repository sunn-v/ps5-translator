import SwiftUI
import VietSubKit

struct HostListView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @State private var pairing: PS5Host?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if model.discovered.isEmpty {
                ContentUnavailableView("Đang tìm PS5 trong mạng…", systemImage: "playstation.logo",
                                       description: Text("PS5 và Mac phải cùng mạng LAN, PS5 bật Remote Play."))
            } else {
                List(model.discovered) { host in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(host.name).font(.headline)
                            Text("\(host.address) · \(stateText(host.state))\(host.runningApp.map { " · \($0)" } ?? "")")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        actions(for: host)
                    }
                    .padding(.vertical, 4)
                }
            }
            if let message = model.message {
                Text(message).font(.callout).foregroundStyle(.secondary).padding(12)
            }
        }
        .sheet(item: $pairing) { PairSheet(host: $0) }
        .toolbar {
            // Chạy pipeline phụ đề trên video quay sẵn (không cần PS5): thử OCR + dịch + overlay.
            Button("Mở video thử…", systemImage: "film") { openVideo() }
        }
    }

    private func openVideo() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.movie]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        openWindow(id: "stream", value: StreamSource.file(url))
    }

    @ViewBuilder
    private func actions(for host: PS5Host) -> some View {
        if model.registration(for: host) == nil {
            Button("Ghép máy…") { pairing = host }
        } else if host.state == .standby {
            Button("Đánh thức") { model.wake(host) }
        } else {
            Button("Chơi") { openWindow(id: "stream", value: StreamSource.ps5(hostID: host.id)) }
                .keyboardShortcut(.defaultAction)
        }
    }

    private func stateText(_ s: PS5Host.State) -> String {
        switch s {
        case .ready: "đang bật"
        case .standby: "đang nghỉ"
        case .unknown: "không rõ"
        }
    }
}
