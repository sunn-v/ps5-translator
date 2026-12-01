import Foundation
import Network
import Observation
import VietSubKit

@MainActor @Observable
final class AppModel {
    var discovered: [PS5Host] = []
    var registered: [RegisteredHost] = HostStore.load()
    /// PSN account ID (8 byte) — là định danh, không phải bí mật, nên để UserDefaults.
    var accountID: Data? = UserDefaults.standard.data(forKey: "psnAccountID") {
        didSet { UserDefaults.standard.set(accountID, forKey: "psnAccountID") }
    }
    var message: String?

    @ObservationIgnored private var discovery: Discovery?
    @ObservationIgnored private let pathMonitor = NWPathMonitor()

    /// Hồ sơ game đóng gói kèm app (profiles/gta6.yaml). shortcut: chỉ một game; chọn theo titleid PS5 khi có game thứ hai.
    nonisolated static let bundledProfile = Bundle.main.url(forResource: ProfileStore.defaultID, withExtension: "yaml")
    /// Đọc lại mỗi lần mở cửa sổ stream: bản người dùng sửa (nếu có) thắng bản đóng gói.
    nonisolated static var profile: Profile? { ProfileStore.load(bundled: bundledProfile).profile }

    /// Bắt đầu tìm PS5 và tự khởi động lại khi mạng đổi (Mac thức dậy, đổi Wi-Fi): discovery chọn card
    /// mạng để broadcast lúc start, mạng chưa lên lúc đó thì sẽ không bao giờ thấy PS5.
    func startDiscovery() {
        guard discovery == nil else { return }
        restartDiscovery()
        pathMonitor.pathUpdateHandler = { [weak self] path in
            guard path.status == .satisfied else { return }
            Task { @MainActor in self?.restartDiscovery() }
        }
        pathMonitor.start(queue: .main)
    }

    private func restartDiscovery() {
        discovery?.stop()
        discovery = nil
        let d = Discovery { [weak self] hosts in
            // PS5 đang chuyển sang nghỉ có lúc trả địa chỉ 0.0.0.0: bỏ qua, kẻo "Đánh thức" gửi vào hư không.
            Task { @MainActor in self?.discovered = hosts.filter { $0.isPS5 && !["", "0.0.0.0"].contains($0.address) } }
        }
        do {
            try d.start()
            discovery = d
        } catch {
            message = "\(error)"
        }
    }

    func registration(for host: PS5Host) -> RegisteredHost? {
        registered.first { $0.id == host.id }
    }

    func host(id: String) -> PS5Host? {
        discovered.first { $0.id == id }
    }

    func add(_ host: RegisteredHost) throws {
        registered.removeAll { $0.id == host.id }
        registered.append(host)
        try HostStore.save(registered)
    }

    func wake(_ host: PS5Host) {
        guard let reg = registration(for: host) else { return }
        do {
            try Discovery.wake(address: host.address, registKey: reg.registKey)
            message = "Đã gửi lệnh đánh thức \(host.name)"
        } catch {
            message = "\(error)"
        }
    }
}
