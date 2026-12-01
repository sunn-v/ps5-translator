import Foundation
import Network

/// Đẩy phụ đề + khối dịch màn hình sang app Android TV qua LAN: Bonjour `_vietsub._tcp` + WebSocket (JSON text).
/// TV chỉ nhận; Mac không nhận lệnh nào từ TV. Máy mới kết nối nhận ngay trạng thái mới nhất.
// shortcut: chưa có mã ghép — máy nào trong LAN cũng đọc được phụ đề đang hiện; thêm mã ghép 8 số khi cần riêng tư.
public final class TvLink: @unchecked Sendable {
    public static let serviceType = "_vietsub._tcp"

    private let queue = DispatchQueue(label: "vietsub.tvlink")
    private var listener: NWListener?
    private var clients: [ObjectIdentifier: NWConnection] = [:] // chỉ dùng trên `queue`
    private var latest: [String: Data] = [:]                      // tin mới nhất theo loại, gửi lại cho máy mới vào
    private let onClients: @Sendable (Int) -> Void

    /// `onClients`: số TV đang kết nối (gọi trên luồng riêng).
    public init(onClients: @escaping @Sendable (Int) -> Void = { _ in }) {
        self.onClients = onClients
    }

    deinit {
        // Không gọi stop(): closure giữ `self` trong lúc đang huỷ làm sập app. Lúc này không còn ai khác giữ object
        // (mọi handler chỉ giữ weak self) nên đụng `clients` trực tiếp là an toàn.
        listener?.cancel()
        clients.values.forEach { $0.cancel() }
    }

    /// `advertise`: quảng bá Bonjour để TV tự tìm thấy (test thì tắt).
    public func start(name: String = Host.current().localizedName ?? "VietSub", advertise: Bool = true) throws {
        let params = NWParameters.tcp
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        params.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        let l = try NWListener(using: params, on: .any)
        if advertise { l.service = NWListener.Service(name: name, type: Self.serviceType) }
        l.newConnectionHandler = { [weak self] c in self?.accept(c) }
        l.start(queue: queue)
        listener = l
    }

    public func stop() {
        listener?.cancel()
        listener = nil
        queue.async { [self] in
            clients.values.forEach { $0.cancel() }
            clients.removeAll()
        }
    }

    /// Cổng đang nghe (nil khi chưa sẵn sàng).
    public var port: UInt16? { listener?.port?.rawValue }

    /// Gửi tới mọi TV và nhớ làm trạng thái mới nhất của loại `kind` ("sub", "screen").
    public func send(kind: String, _ json: [String: Any]) {
        var json = json
        json["t"] = kind
        guard let data = try? JSONSerialization.data(withJSONObject: json) else { return }
        queue.async { [self] in
            latest[kind] = data
            clients.values.forEach { transmit(data, to: $0) }
        }
    }

    private func accept(_ c: NWConnection) {
        let id = ObjectIdentifier(c)
        c.stateUpdateHandler = { [weak self, weak c] state in
            guard let self, let c else { return }
            switch state {
            case .ready:
                clients[id] = c
                onClients(clients.count)
                latest.values.forEach { self.transmit($0, to: c) }
                drain(c)
            case .failed, .cancelled:
                if clients.removeValue(forKey: id) != nil { onClients(clients.count) }
            default:
                break
            }
        }
        c.start(queue: queue)
    }

    /// Đọc bỏ mọi thứ TV gửi lên, chỉ để biết khi nào kết nối đóng.
    private func drain(_ c: NWConnection) {
        c.receiveMessage { [weak self] _, _, _, error in
            if error == nil { self?.drain(c) } else { c.cancel() }
        }
    }

    private func transmit(_ data: Data, to c: NWConnection) {
        let meta = NWProtocolWebSocket.Metadata(opcode: .text)
        let ctx = NWConnection.ContentContext(identifier: "vietsub", metadata: [meta])
        c.send(content: data, contentContext: ctx, isComplete: true, completion: .idempotent)
    }
}
