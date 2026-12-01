import Foundation

/// T2 qua Claude Messages API (HTTP thô vì Swift chưa có SDK chính thức), stream SSE.
public struct ClaudeTranslator: AITranslator {
    public static let models = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-haiku-5-5"]

    let apiKey: String
    let model: String
    let system: String
    var screenSystem = ""

    func body(line: String, context: [ContextLine]) throws -> Data {
        try body(system: system, user: llmUserPrompt(context: context, line: line), maxTokens: 4096)
    }

    /// `maxTokens` gồm cả thinking (Opus/Sonnet 5.5 luôn có); câu phụ đề thật chỉ vài chục token.
    func body(system: String, user: String, maxTokens: Int) throws -> Data {
        var json: [String: Any] = [
            "model": model,
            "max_tokens": maxTokens,
            "stream": true,
            "output_config": ["effort": "low"], // câu ngắn: thinking ít nhất để token đầu về sớm
            // System cố định theo game → đánh dấu cache (dưới ngưỡng tối thiểu thì API tự bỏ qua).
            "system": [["type": "text", "text": system, "cache_control": ["type": "ephemeral"]]],
            "messages": [["role": "user", "content": user]],
        ]
        if Self.hasServerFallback(model) { json["fallbacks"] = "default" }
        return try JSONSerialization.data(withJSONObject: json)
    }

    /// Haiku 5.5 không có fallback phía server khi bị từ chối.
    static func hasServerFallback(_ model: String) -> Bool { !model.contains("haiku") }

    public func translate(line: String, context: [ContextLine]) async throws -> AIOutput {
        try await complete(body(line: line, context: context))
    }

    public func translateScreen(items: [String]) async throws -> [String] {
        let out = try await complete(body(system: screenSystem, user: llmScreenUserPrompt(items: items), maxTokens: 8192))
        return parseNumberedLines(output: out.vi, count: UInt32(items.count))
    }

    private func complete(_ body: Data) async throws -> AIOutput {
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2026-10-21", forHTTPHeaderField: "anthropic-version")
        if Self.hasServerFallback(model) { req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta") }
        req.httpBody = body

        var sse = ClaudeSSE()
        let t = try await streamSSE(req) { try sse.feed($0) }
        if sse.stopReason == "refusal" { throw AIFailure.refused("refusal") }
        let vi = sse.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vi.isEmpty else { throw AIFailure.empty }
        return AIOutput(vi: vi, firstTokenMs: t.firstTokenMs, totalMs: t.totalMs)
    }
}

/// Gom chữ từ stream SSE của Messages API (chỉ text_delta; thinking/fallback block bỏ qua).
struct ClaudeSSE {
    private(set) var text = ""
    private(set) var stopReason: String?

    /// Trả true nếu dòng này thêm chữ. Ném lỗi khi stream báo `error`.
    mutating func feed(_ line: String) throws -> Bool {
        guard let obj = sseJSON(line) else { return false }
        switch obj["type"] as? String {
        case "content_block_delta":
            guard let d = obj["delta"] as? [String: Any], d["type"] as? String == "text_delta",
                  let t = d["text"] as? String else { return false }
            text += t
            return !t.isEmpty
        case "message_delta":
            stopReason = (obj["delta"] as? [String: Any])?["stop_reason"] as? String ?? stopReason
        case "error":
            let msg = ((obj["error"] as? [String: Any])?["message"] as? String) ?? "stream error"
            throw AIFailure.http(0, msg)
        default:
            break
        }
        return false
    }
}
