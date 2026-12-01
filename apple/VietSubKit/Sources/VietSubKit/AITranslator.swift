import Foundation

/// T2: bản dịch AI thay bản dịch máy tại chỗ. Mỗi nhà cung cấp một struct; prompt dựng ở core (Rust).
public protocol AITranslator: Sendable {
    func translate(line: String, context: [ContextLine]) async throws -> AIOutput
    /// Cả màn hình (điện thoại/menu) một lần gọi; phần tử rỗng = AI không trả, bên gọi dùng bản máy.
    func translateScreen(items: [String]) async throws -> [String]
}

public struct AIOutput: Sendable {
    public let vi: String
    public let firstTokenMs: Double
    public let totalMs: Double
}

public enum AIFailure: Error, CustomStringConvertible {
    case http(Int, String)
    case refused(String)
    case empty

    public var description: String {
        switch self {
        case let .http(code, message): "lỗi \(code): \(message.prefix(200))"
        case let .refused(why): "từ chối dịch câu này (\(why))"
        case .empty: "không trả bản dịch"
        }
    }
}

public enum AIProvider: String, CaseIterable, Sendable {
    case claude, gemini

    public static let key = "aiProvider"
    public static var current: AIProvider {
        UserDefaults.standard.string(forKey: key).flatMap(AIProvider.init) ?? .claude
    }

    public var displayName: String { self == .claude ? "Claude" : "Gemini" }
    public var models: [String] { self == .claude ? ClaudeTranslator.models : GeminiTranslator.models }
    /// Claude giữ khoá cũ "aiModel" để không mất lựa chọn đã lưu.
    public var modelKey: String { self == .claude ? AISettings.modelKey : "aiModel.gemini" }
    public var keyAccount: String { self == .claude ? "anthropic-api-key" : "gemini-api-key" }
    public var model: String { UserDefaults.standard.string(forKey: modelKey) ?? models[0] }

    /// nil nếu chưa lưu API key cho nhà cung cấp này.
    public func translator(profile: Profile) -> AITranslator? {
        guard let key = Keychain.read(keyAccount).map({ String(decoding: $0, as: UTF8.self) }), !key.isEmpty
        else { return nil }
        let system = llmSystemPrompt(profile: profile), screen = llmScreenSystemPrompt(profile: profile)
        return self == .claude
            ? ClaudeTranslator(apiKey: key, model: model, system: system, screenSystem: screen)
            : GeminiTranslator(apiKey: key, model: model, system: system, screenSystem: screen)
    }
}

/// Gửi request stream, đưa từng dòng SSE cho `onLine` (trả true khi dòng đó thêm chữ).
/// HTTP khác 200 → AIFailure.http với `message` lấy từ body JSON {"error": {"message": …}} của cả hai bên.
func streamSSE(_ req: URLRequest, onLine: (String) throws -> Bool) async throws -> (firstTokenMs: Double, totalMs: Double) {
    let start = DispatchTime.now()
    let ms = { Double(DispatchTime.now().uptimeNanoseconds - start.uptimeNanoseconds) / 1e6 }
    let (bytes, resp) = try await URLSession.shared.bytes(for: req)
    let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
    guard status == 200 else {
        var body = ""
        for try await l in bytes.lines { body += l }
        throw AIFailure.http(status, errorMessage(body) ?? body)
    }
    var first: Double?
    for try await l in bytes.lines {
        if try onLine(l), first == nil { first = ms() }
    }
    return (first ?? ms(), ms())
}

/// `{"error": {"message": "…", "code"/"type": "…"}}` → "code: message".
func errorMessage(_ json: String) -> String? {
    guard let obj = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any],
          let err = obj["error"] as? [String: Any], let msg = err["message"] as? String else { return nil }
    let code = (err["code"] as? String) ?? (err["type"] as? String)
    return code.map { "\($0): \(msg)" } ?? msg
}

func sseJSON(_ line: String) -> [String: Any]? {
    guard line.hasPrefix("data:") else { return nil }
    return try? JSONSerialization.jsonObject(with: Data(line.dropFirst(5).utf8)) as? [String: Any]
}
