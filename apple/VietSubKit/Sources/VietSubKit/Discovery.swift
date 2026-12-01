import ChiakiLib
import Darwin
import Foundation
import os

private let chiakiLogger = Logger(subsystem: "cafe.getapps.vietsub", category: "chiaki")

/// Một ChiakiLog dùng chung, đẩy log của chiaki sang os.Logger (xem bằng Console.app, lọc "chiaki").
nonisolated(unsafe) let chiakiLog: UnsafeMutablePointer<ChiakiLog> = {
    let log = UnsafeMutablePointer<ChiakiLog>.allocate(capacity: 1)
    let mask = CHIAKI_LOG_ERROR.rawValue | CHIAKI_LOG_WARNING.rawValue | CHIAKI_LOG_INFO.rawValue
    chiaki_log_init(log, mask, { level, msg, _ in
        guard let msg else { return }
        let text = String(cString: msg)
        switch level {
        case CHIAKI_LOG_ERROR: chiakiLogger.error("\(text, privacy: .public)")
        case CHIAKI_LOG_WARNING: chiakiLogger.warning("\(text, privacy: .public)")
        default: chiakiLogger.info("\(text, privacy: .public)")
        }
    }, nil)
    return log
}()

public struct ChiakiError: Error, CustomStringConvertible {
    public let description: String
    init(_ what: String, _ code: ChiakiErrorCode) {
        description = "\(what): \(String(cString: chiaki_error_string(code)))"
    }
    init(_ description: String) { self.description = description }
}

public struct PS5Host: Identifiable, Hashable, Sendable {
    public enum State: Sendable { case ready, standby, unknown }
    /// host-id từ discovery = MAC dạng hex, trùng `RegisteredHost.id`.
    public let id: String
    public let name: String
    public let address: String
    public let state: State
    public let isPS5: Bool
    public let runningApp: String?
    /// ChiakiTarget.rawValue, dùng khi đăng ký.
    public let target: UInt32

    init(_ h: ChiakiDiscoveryHost) {
        func str(_ p: UnsafePointer<CChar>?) -> String? { p.map { String(cString: $0) } }
        var h = h
        id = (str(h.host_id) ?? "").uppercased()
        name = str(h.host_name) ?? "PlayStation"
        address = str(h.host_addr) ?? ""
        state = h.state == CHIAKI_DISCOVERY_HOST_STATE_READY ? .ready
            : h.state == CHIAKI_DISCOVERY_HOST_STATE_STANDBY ? .standby : .unknown
        isPS5 = chiaki_discovery_host_is_ps5(&h)
        runningApp = str(h.running_app_name)
        target = chiaki_discovery_host_system_version_target(&h).rawValue
    }
}

/// Quét PS5 trong LAN liên tục (broadcast UDP mỗi 500 ms). Callback chạy trên luồng của chiaki.
public final class Discovery: @unchecked Sendable {
    private let service = UnsafeMutablePointer<ChiakiDiscoveryService>.allocate(capacity: 1)
    private let onChange: @Sendable ([PS5Host]) -> Void
    private let lock = NSLock()
    private var running = false

    public init(onChange: @escaping @Sendable ([PS5Host]) -> Void) {
        self.onChange = onChange
    }

    deinit {
        stop()
        service.deallocate()
    }

    public func start() throws {
        lock.lock(); defer { lock.unlock() }
        guard !running else { return }
        var opts = ChiakiDiscoveryServiceOptions()
        opts.ping_ms = 500
        opts.ping_initial_ms = 0
        opts.hosts_max = 16
        opts.host_drop_pings = 3
        opts.cb = { hosts, count, user in
            let me = Unmanaged<Discovery>.fromOpaque(user!).takeUnretainedValue()
            me.onChange((0..<count).map { PS5Host(hosts![$0]) })
        }
        opts.cb_user = Unmanaged.passUnretained(self).toOpaque()

        // Gửi tới broadcast của từng card (Wi-Fi + Ethernet + ...). 255.255.255.255 chỉ dùng khi không có card nào:
        // nó đi theo route mặc định, khi bật VPN thì báo "No route to host" mỗi 500 ms.
        var cards = interfaceBroadcasts()
        var send = sockaddrStorage(broadcast: cards.isEmpty ? INADDR_BROADCAST : cards.removeFirst())
        var extra = cards.map { sockaddrStorage(broadcast: $0) }
        let err = withUnsafeMutablePointer(to: &send) { sendPtr in
            extra.withUnsafeMutableBufferPointer { buf in
                opts.send_addr = sendPtr
                opts.send_addr_size = MemoryLayout<sockaddr_in>.size
                opts.broadcast_addrs = buf.baseAddress
                opts.broadcast_num = buf.count
                return chiaki_discovery_service_init(service, &opts, chiakiLog) // sao chép địa chỉ
            }
        }
        guard err == CHIAKI_ERR_SUCCESS else { throw ChiakiError("Discovery", err) }
        running = true
    }

    public func stop() {
        lock.lock(); defer { lock.unlock() }
        guard running else { return }
        chiaki_discovery_service_fini(service)
        running = false
    }

    /// Gửi gói đánh thức PS5 đang ngủ (cần regist key của máy đã đăng ký).
    public static func wake(address: String, registKey: Data) throws {
        // regist key là chuỗi hex ASCII (≤ 8 ký tự) đệm \0, PS5 nhận nó dưới dạng số.
        let hex = String(decoding: registKey.prefix { $0 != 0 }, as: UTF8.self)
        guard hex.count <= 8, let credential = UInt64(hex, radix: 16) else {
            throw ChiakiError("Regist key không hợp lệ để đánh thức")
        }
        let err = chiaki_discovery_wakeup(chiakiLog, nil, address, credential, true)
        guard err == CHIAKI_ERR_SUCCESS else { throw ChiakiError("Đánh thức", err) }
    }
}

private func sockaddrStorage(broadcast addr: in_addr_t) -> sockaddr_storage {
    var sin = sockaddr_in()
    sin.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    sin.sin_family = sa_family_t(AF_INET)
    sin.sin_addr.s_addr = addr
    var ss = sockaddr_storage()
    withUnsafeBytes(of: &sin) { src in
        withUnsafeMutableBytes(of: &ss) { $0.copyMemory(from: src) }
    }
    return ss
}

/// Địa chỉ broadcast IPv4 (thứ tự mạng) của các card đang bật.
private func interfaceBroadcasts() -> [in_addr_t] {
    var list: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&list) == 0 else { return [] }
    defer { freeifaddrs(list) }
    var out: [in_addr_t] = []
    for ifa in sequence(first: list, next: { $0?.pointee.ifa_next }).compactMap({ $0?.pointee }) {
        let flags = Int32(ifa.ifa_flags)
        guard flags & IFF_UP != 0, flags & IFF_BROADCAST != 0, flags & IFF_LOOPBACK == 0,
              ifa.ifa_addr?.pointee.sa_family == sa_family_t(AF_INET), let bcast = ifa.ifa_dstaddr
        else { continue }
        let addr = bcast.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr.s_addr }
        if addr != 0, addr != INADDR_BROADCAST, !out.contains(addr) { out.append(addr) }
    }
    return out
}
