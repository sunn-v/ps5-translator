import Foundation

/// Lấy PSN account ID (8 byte) bằng OAuth của client Remote Play — cùng cách chiaki-ng
/// (`gui/include/psnaccountid.h`, `scripts/psn-account-id.py`). UI mở `loginURL` trong WKWebView,
/// bắt URL chuyển hướng có `code`, rồi gọi `accountID(code:)`.
public enum PSNAuth {
    // Client ID/secret công khai của app Remote Play Windows, chiaki-ng dùng y hệt.
    static let clientID = "ba495a24-818c-472b-b12d-ff231c1b5745"
    static let clientSecret = "mvaiZkRsAsI1IBkY"
    static let redirect = "https://remoteplay.dl.playstation.net/remoteplay/redirect"
    static let tokenURL = URL(string: "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/token")!

    public static let loginURL = URL(string:
        "https://auth.api.sonyentertainmentnetwork.com/2.0/oauth/authorize?service_entity=urn:service-entity:psn"
        + "&response_type=code&client_id=\(clientID)&redirect_uri=\(redirect)&scope=psn:clientapp"
        + "&request_locale=en_US&ui=pr&service_logo=ps&layout_type=popup&smcid=remoteplay&prompt=always"
        + "&PlatformPrivacyWs1=minimal&")!

    /// `code` nếu `url` là trang chuyển hướng sau khi đăng nhập xong, ngược lại nil.
    public static func code(fromRedirect url: URL) -> String? {
        guard url.absoluteString.hasPrefix(redirect),
              let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems
        else { return nil }
        return items.first { $0.name == "code" }?.value.flatMap { $0.isEmpty ? nil : $0 }
    }

    public static func accountID(code: String) async throws -> Data {
        let auth = "Basic " + Data("\(clientID):\(clientSecret)".utf8).base64EncodedString()

        var form = URLComponents()
        form.queryItems = [.init(name: "grant_type", value: "authorization_code"),
                           .init(name: "code", value: code),
                           .init(name: "redirect_uri", value: redirect)]
        var req = URLRequest(url: tokenURL)
        req.httpMethod = "POST"
        req.setValue(auth, forHTTPHeaderField: "Authorization")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.httpBody = Data((form.percentEncodedQuery ?? "").utf8)
        let token = try await json(req)["access_token"] as? String
        guard let token else { throw ChiakiError("PSN không trả access_token") }

        var info = URLRequest(url: tokenURL.appendingPathComponent(token))
        info.setValue(auth, forHTTPHeaderField: "Authorization")
        let userID = try await json(info)["user_id"]
        guard let userID = (userID as? String).flatMap({ UInt64($0) }) ?? (userID as? NSNumber)?.uint64Value
        else { throw ChiakiError("PSN không trả user_id") }
        return accountIDBytes(userID)
    }

    /// Account ID người dùng dán vào: base64 8 byte (chiaki-ng, PXPlay, script psn-account-id) hoặc user_id dạng số.
    public static func accountID(parsing text: String) -> Data? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let n = UInt64(t) { return accountIDBytes(n) }
        guard let d = Data(base64Encoded: t), d.count == 8 else { return nil }
        return d
    }

    /// user_id dạng số → 8 byte little-endian, đúng định dạng `psn_account_id` của chiaki.
    static func accountIDBytes(_ userID: UInt64) -> Data {
        withUnsafeBytes(of: userID.littleEndian) { Data($0) }
    }

    private static func json(_ req: URLRequest) async throws -> [String: Any] {
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200,
              let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { throw ChiakiError("PSN lỗi HTTP \((resp as? HTTPURLResponse)?.statusCode ?? -1)") }
        return obj
    }
}
