import Foundation
import Synchronization
import Testing
import VietSubKit

// Chạy discovery thật ~2 s: kiểm tra start/stop không treo/crash; in PS5 tìm được (nếu có) để dò LAN.
@Test func discoveryStartsAndStops() async throws {
    let found = Mutex<[PS5Host]>([])
    let d = Discovery { hosts in found.withLock { $0 = hosts } }
    try d.start()
    try await Task.sleep(for: .seconds(2))
    d.stop()
    for h in found.withLock({ $0 }) {
        print("PS5 trên LAN: \(h.name) \(h.address) \(h.state) ps5=\(h.isPS5) id=\(h.id)")
    }
}
