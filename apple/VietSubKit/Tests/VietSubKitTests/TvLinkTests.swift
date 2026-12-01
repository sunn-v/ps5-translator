import Foundation
import Network
import Synchronization
import Testing
@testable import VietSubKit

/// Một TV giả: WebSocket tới server của Mac trên máy này.
private func connect(_ port: UInt16) -> URLSessionWebSocketTask {
    let task = URLSession.shared.webSocketTask(with: URL(string: "ws://127.0.0.1:\(port)")!)
    task.resume()
    return task
}

private func next(_ task: URLSessionWebSocketTask) async throws -> [String: Any] {
    guard case let .string(s) = try await task.receive(),
          let obj = try JSONSerialization.jsonObject(with: Data(s.utf8)) as? [String: Any] else { return [:] }
    return obj
}

@Test func tvReceivesSubtitlesAndLateJoinerGetsLatest() async throws {
    let link = TvLink()
    try link.start(advertise: false)
    var port: UInt16?
    for _ in 0..<50 where port == nil || port == 0 {
        try await Task.sleep(for: .milliseconds(20))
        port = link.port
    }
    let p = try #require(port)

    let tv1 = connect(p)
    try await Task.sleep(for: .milliseconds(200)) // chờ bắt tay WebSocket xong
    link.send(kind: "sub", ["id": 7, "vi": "Jason: Bám chắc vào!"])
    let m = try await next(tv1)
    #expect(m["t"] as? String == "sub" && m["vi"] as? String == "Jason: Bám chắc vào!")

    // TV bật sau vẫn nhận ngay câu đang hiện
    let tv2 = connect(p)
    let late = try await next(tv2)
    #expect(late["id"] as? Int == 7)

    tv1.cancel(with: .goingAway, reason: nil)
    tv2.cancel(with: .goingAway, reason: nil)
    link.stop()
}

/// TV tìm Mac bằng Bonjour (NsdManager bên Android tương đương NWBrowser ở đây): dịch vụ phải được quảng bá.
@Test func tvLinkIsDiscoverableOverBonjour() async throws {
    let name = "VietSub-test-\(UUID().uuidString.prefix(6))"
    let link = TvLink()
    try link.start(name: name, advertise: true)
    defer { link.stop() }

    let browser = NWBrowser(for: .bonjour(type: TvLink.serviceType, domain: nil), using: .tcp)
    let found = Mutex(false)
    browser.browseResultsChangedHandler = { results, _ in
        if results.contains(where: { if case let .service(n, _, _, _) = $0.endpoint { n == name } else { false } }) {
            found.withLock { $0 = true }
        }
    }
    browser.start(queue: .global())
    for _ in 0..<50 where !found.withLock({ $0 }) { try await Task.sleep(for: .milliseconds(100)) }
    browser.cancel()
    #expect(found.withLock { $0 }, "không thấy \(name) qua Bonjour")
}
