import SwiftUI
import VietSubKit
import WebKit

/// Ghép máy: (1) đăng nhập PSN nếu chưa có account ID, (2) nhập mã 8 số trên PS5.
struct PairSheet: View {
    let host: PS5Host
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var pin = ""
    @State private var pastedID = ""
    @State private var useLogin = false
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.accountID == nil {
                Text("Tài khoản PSN đang dùng trên PS5").font(.headline)
                Picker("", selection: $useLogin) {
                    Text("Dán Account ID").tag(false)
                    Text("Đăng nhập PSN").tag(true)
                }
                .pickerStyle(.segmented).labelsHidden()
                if useLogin {
                    PSNLoginView { code in
                        busy = true
                        Task {
                            do { model.accountID = try await PSNAuth.accountID(code: code) } catch { self.error = "\(error)" }
                            busy = false
                        }
                    }
                    .frame(width: 460, height: 480)
                } else {
                    Text("Account ID dạng base64 (vd. lấy từ chiaki-ng, PXPlay) hoặc dạng số.")
                        .font(.callout).foregroundStyle(.secondary)
                    TextField("Account ID", text: $pastedID)
                        .textFieldStyle(.roundedBorder)
                        .font(.body.monospaced())
                        .onSubmit(usePastedID)
                    Button("Dùng ID này", action: usePastedID).disabled(pastedID.isEmpty)
                }
            } else {
                Text("Ghép với \(host.name)").font(.headline)
                Text("Trên PS5: Cài đặt → Hệ thống → Remote Play → Liên kết thiết bị, rồi nhập mã 8 số hiện ra.")
                    .fixedSize(horizontal: false, vertical: true)
                TextField("Mã 8 số", text: $pin)
                    .textFieldStyle(.roundedBorder)
                    .font(.title2.monospacedDigit())
                    .onSubmit(pair)
                Button("Đăng xuất PSN") { model.accountID = nil }.buttonStyle(.link)
            }
            if let error { Text(error).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true) }
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("Huỷ", role: .cancel) { dismiss() }
                if model.accountID != nil {
                    Button("Ghép", action: pair).keyboardShortcut(.defaultAction).disabled(busy || !pinValid)
                }
            }
        }
        .padding(20)
        .frame(minWidth: 420)
    }

    private func usePastedID() {
        guard let id = PSNAuth.accountID(parsing: pastedID) else {
            error = "Account ID không hợp lệ: cần base64 của 8 byte (thường 12 ký tự, kết thúc bằng \"=\") hoặc dạng số."
            return
        }
        error = nil
        model.accountID = id
    }

    private var pinValid: Bool { pin.count == 8 && pin.allSatisfy(\.isASCII) && UInt32(pin) != nil }

    private func pair() {
        guard pinValid, let accountID = model.accountID, let pinValue = UInt32(pin) else { return }
        busy = true
        error = nil
        Task {
            do {
                try model.add(try await Registration.register(host: host, accountID: accountID, pin: pinValue))
                dismiss()
            } catch {
                self.error = "\(error)"
            }
            busy = false
        }
    }
}

/// Trang đăng nhập PSN; bắt URL chuyển hướng có `code` thay vì bắt người dùng copy-paste.
struct PSNLoginView: NSViewRepresentable {
    let onCode: (String) -> Void

    func makeNSView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent() // không giữ cookie PSN sau khi đóng
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.load(URLRequest(url: PSNAuth.loginURL))
        return web
    }

    func updateNSView(_ nsView: WKWebView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onCode: onCode) }

    @MainActor final class Coordinator: NSObject, WKNavigationDelegate {
        let onCode: (String) -> Void
        init(onCode: @escaping (String) -> Void) { self.onCode = onCode }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
            if let url = action.request.url, let code = PSNAuth.code(fromRedirect: url) {
                onCode(code)
                return .cancel
            }
            return .allow
        }
    }
}
