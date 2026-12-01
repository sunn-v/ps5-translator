import ChiakiLib
import Foundation
import Security

/// PS5 đã ghép (kết quả đăng ký bằng PIN). Khóa bí mật → chỉ lưu trong Keychain (`HostStore`).
public struct RegisteredHost: Codable, Identifiable, Hashable, Sendable {
    /// MAC hex in hoa, trùng `PS5Host.id`.
    public var id: String
    public var nickname: String
    public var target: UInt32
    public var registKey: Data // CHIAKI_SESSION_AUTH_SIZE
    public var rpKey: Data     // "morning"

    init(_ h: ChiakiRegisteredHost) {
        var h = h
        id = withUnsafeBytes(of: &h.server_mac) { $0.map { String(format: "%02X", $0) }.joined() }
        nickname = withUnsafeBytes(of: &h.server_nickname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        target = h.target.rawValue
        registKey = withUnsafeBytes(of: &h.rp_regist_key) { Data($0) }
        rpKey = withUnsafeBytes(of: &h.rp_key) { Data($0) }
    }
}

public enum Registration {
    /// Ghép với PS5 bằng mã 8 số ở Cài đặt → Hệ thống → Remote Play → Liên kết thiết bị.
    public static func register(host: PS5Host, accountID: Data, pin: UInt32) async throws -> RegisteredHost {
        guard accountID.count == Int(CHIAKI_PSN_ACCOUNT_ID_SIZE) else { throw ChiakiError("Account ID phải đủ 8 byte") }
        let box = RegistBox()
        defer { box.finish() }
        return try await withCheckedThrowingContinuation { cont in
            box.cont = cont
            var info = ChiakiRegistInfo()
            info.target = ChiakiTarget(rawValue: host.target)
            info.broadcast = false
            info.pin = pin
            withUnsafeMutableBytes(of: &info.psn_account_id) { _ = accountID.copyBytes(to: $0) }
            let err = host.address.withCString { addr in
                info.host = addr // chiaki strdup lại
                return chiaki_regist_start(box.regist, chiakiLog, &info, { event, user in
                    let box = Unmanaged<RegistBox>.fromOpaque(user!).takeUnretainedValue()
                    let ev = event!.pointee
                    switch ev.type {
                    case CHIAKI_REGIST_EVENT_TYPE_FINISHED_SUCCESS:
                        box.resume(.success(RegisteredHost(ev.registered_host.pointee)))
                    case CHIAKI_REGIST_EVENT_TYPE_FINISHED_CANCELED:
                        box.resume(.failure(ChiakiError("Đã huỷ đăng ký")))
                    default:
                        box.resume(.failure(ChiakiError("Đăng ký thất bại — kiểm tra mã PIN và tài khoản PSN trên PS5")))
                    }
                }, Unmanaged.passUnretained(box).toOpaque())
            }
            if err == CHIAKI_ERR_SUCCESS {
                box.started = true
            } else {
                box.resume(.failure(ChiakiError("Đăng ký", err)))
            }
        }
    }
}

private final class RegistBox: @unchecked Sendable {
    let regist = UnsafeMutablePointer<ChiakiRegist>.allocate(capacity: 1)
    var cont: CheckedContinuation<RegisteredHost, Error>?
    var started = false

    func resume(_ r: Result<RegisteredHost, Error>) {
        cont?.resume(with: r)
        cont = nil
    }

    /// Gọi sau khi continuation đã trả về (không gọi trong callback: fini join chính luồng đó).
    func finish() {
        if started { chiaki_regist_fini(regist) }
        regist.deallocate()
    }
}

/// Danh sách máy đã ghép, lưu một mục Keychain (JSON).
public enum HostStore {
    public static func load() -> [RegisteredHost] {
        Keychain.read("registered-hosts").flatMap { try? JSONDecoder().decode([RegisteredHost].self, from: $0) } ?? []
    }

    public static func save(_ hosts: [RegisteredHost]) throws {
        try Keychain.write("registered-hosts", try JSONEncoder().encode(hosts))
    }
}

/// Mục Keychain generic-password của app (khoá ghép máy, API key).
public enum Keychain {
    private static func query(_ account: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "cafe.getapps.vietsub", kSecAttrAccount: account]
    }

    public static func read(_ account: String) -> Data? {
        var q = query(account)
        q[kSecReturnData] = true
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess else { return nil }
        return out as? Data
    }

    public static func write(_ account: String, _ data: Data) throws {
        var status = SecItemUpdate(query(account) as CFDictionary, [kSecValueData: data] as CFDictionary)
        if status == errSecItemNotFound {
            var q = query(account)
            q[kSecValueData] = data
            q[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            status = SecItemAdd(q as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ChiakiError("Keychain lỗi \(status)") }
    }

    public static func delete(_ account: String) {
        SecItemDelete(query(account) as CFDictionary)
    }
}
