import Foundation

/// T2 qua Gemini Interactions API (`POST /v1beta/interactions?alt=sse`), stream SSE.
/// Theo tài liệu ai.google.dev / aistudio.google.com bản 01/12/2026.
public struct GeminiTranslator: AITranslator {
    /// Flash-Lite: nhanh nhất, mặc định thinking `minimal`; Flash: hiểu ngữ cảnh tốt hơn, thinking thấp nhất là `low`.
    public static let models = ["gemini-3.5-flash-lite", "gemini-3.8-flash"]

    let apiKey: String
    let model: String
    let system: String
    var screenSystem = ""

    /// Mức thinking thấp nhất model nhận: `minimal` chỉ có ở dòng 3.x Flash-Lite / 3.6 Flash.
    static func thinkingLevel(_ model: String) -> String {
        ["gemini-3.5-flash-lite", "gemini-3.1-flash-lite", "gemini-3.6-flash"].contains(model) ? "minimal" : "low"
    }

    func body(line: String, context: [ContextLine]) throws -> Data {
        try body(system: system, input: llmUserPrompt(context: context, line: line), maxTokens: 2048)
    }

    /// `maxTokens` tính cả thinking; câu phụ đề thật chỉ vài chục token.
    func body(system: String, input: String, maxTokens: Int) throws -> Data {
        let json: [String: Any] = [
            "model": model,
            "system_instruction": system,
            "input": input,
            "stream": true,
            "store": false, // không lưu hội thoại phía Google
            "generation_config": ["max_output_tokens": maxTokens, "thinking_level": Self.thinkingLevel(model)],
        ]
        return try JSONSerialization.data(withJSONObject: json)
    }

    public func translate(line: String, context: [ContextLine]) async throws -> AIOutput {
        try await complete(body(line: line, context: context))
    }

    public func translateScreen(items: [String]) async throws -> [String] {
        let out = try await complete(body(system: screenSystem, input: llmScreenUserPrompt(items: items), maxTokens: 4096))
        return parseNumberedLines(output: out.vi, count: UInt32(items.count))
    }

    private func complete(_ body: Data) async throws -> AIOutput {
        var req = URLRequest(url: URL(string: "https://generativelanguage.googleapis.com/v1beta/interactions?alt=sse")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        req.setValue("2026-05-20", forHTTPHeaderField: "Api-Revision")
        req.httpBody = body

        var sse = GeminiSSE()
        let t: (firstTokenMs: Double, totalMs: Double)
        do {
            t = try await streamSSE(req) { try sse.feed($0) }
        } catch let AIFailure.http(400, msg) where GeminiSSE.isBlock(msg) {
            throw AIFailure.refused(msg) // chặn an toàn trả HTTP 400 với code "safety"/...
        }
        let vi = sse.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !vi.isEmpty else { throw AIFailure.empty }
        return AIOutput(vi: vi, firstTokenMs: t.firstTokenMs, totalMs: t.totalMs)
    }
}

/// Gom chữ từ stream của Interactions API: `step.delta` có `delta.type == "text"`; thought bỏ qua.
struct GeminiSSE {
    private(set) var text = ""
    private(set) var status: String?

    /// Mã lỗi có nghĩa là bị chặn vì nội dung (không phải lỗi mạng/key).
    static let blockCodes = ["safety", "jailbreak", "prohibited_content", "blocklist", "recitation", "spii", "content_blocked"]
    static func isBlock(_ message: String) -> Bool { blockCodes.contains { message.hasPrefix($0 + ":") } }

    mutating func feed(_ line: String) throws -> Bool {
        guard let obj = sseJSON(line) else { return false } // gồm cả "data: [DONE]"
        switch obj["event_type"] as? String {
        case "step.delta":
            guard let d = obj["delta"] as? [String: Any], d["type"] as? String == "text",
                  let t = d["text"] as? String else { return false }
            text += t
            return !t.isEmpty
        case "interaction.completed":
            status = (obj["interaction"] as? [String: Any])?["status"] as? String
        case "error":
            let err = obj["error"] as? [String: Any]
            let code = err?["code"] as? String ?? "error"
            let msg = "\(code): \(err?["message"] as? String ?? "stream error")"
            throw Self.blockCodes.contains(code) ? AIFailure.refused(msg) : AIFailure.http(0, msg)
        default:
            break
        }
        return false
    }
}
