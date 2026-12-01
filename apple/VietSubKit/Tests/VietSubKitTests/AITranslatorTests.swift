import Foundation
import Testing
@testable import VietSubKit

@Test func sseCollectsOnlyTextDeltas() throws {
    var sse = ClaudeSSE()
    let stream = [
        "event: message_start",
        #"data: {"type":"message_start","message":{"id":"msg_1","type":"message"}}"#,
        #"data: {"type":"content_block_start","index":0,"content_block":{"type":"thinking","thinking":""}}"#,
        #"data: {"type":"content_block_delta","index":0,"delta":{"type":"thinking_delta","thinking":""}}"#,
        #"data: {"type":"content_block_start","index":1,"content_block":{"type":"text","text":""}}"#,
        #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"Jason: Bám "}}"#,
        "",
        #"data: {"type":"content_block_delta","index":1,"delta":{"type":"text_delta","text":"chắc vào!"}}"#,
        #"data: {"type":"message_delta","delta":{"stop_reason":"end_turn"},"usage":{"output_tokens":9}}"#,
        #"data: {"type":"message_stop"}"#,
    ]
    let added = try stream.map { try sse.feed($0) }
    #expect(added.filter { $0 }.count == 2)
    #expect(sse.text == "Jason: Bám chắc vào!")
    #expect(sse.stopReason == "end_turn")
}

@Test func sseSurfacesStreamErrorsAndRefusals() {
    var sse = ClaudeSSE()
    #expect(throws: AIFailure.self) {
        try sse.feed(#"data: {"type":"error","error":{"type":"overloaded_error","message":"Overloaded"}}"#)
    }
    var refused = ClaudeSSE()
    _ = try? refused.feed(#"data: {"type":"message_delta","delta":{"stop_reason":"refusal"}}"#)
    #expect(refused.stopReason == "refusal")
}

@Test func requestBodyMatchesMessagesAPI() throws {
    let profile = try parseProfile(yaml: "id: t\nname: Test\nroi: {x: 0.1, y: 0.7, w: 0.8, h: 0.2}\nnames: [Lucia]")
    let t = ClaudeTranslator(apiKey: "k", model: "claude-opus-5-5", system: llmSystemPrompt(profile: profile))
    let body = try #require(try JSONSerialization.jsonObject(with: t.body(line: "Hold on.", context: [])) as? [String: Any])
    #expect(body["model"] as? String == "claude-opus-5-5")
    #expect(body["stream"] as? Bool == true)
    #expect(body["thinking"] == nil) // Opus 5.5: không gửi thinking (disabled là 400), dùng effort
    #expect((body["output_config"] as? [String: String])?["effort"] == "low")
    #expect(body["fallbacks"] as? String == "default")
    #expect(!ClaudeTranslator.hasServerFallback("claude-haiku-5-5"))
}

// Ví dụ lấy nguyên từ tài liệu Interactions API (aistudio.google.com/docs/streaming).
@Test func geminiSSECollectsStepTextDeltas() throws {
    var sse = GeminiSSE()
    let stream = [
        "event: interaction.created",
        #"data: {"interaction": {"id": "v1_abc123", "status": "in_progress"}, "event_type": "interaction.created"}"#,
        #"data: {"index": 0, "delta": {"type": "thought_summary", "content": {"type": "text", "text": "..."}}, "event_type": "step.delta"}"#,
        #"data: {"index": 1, "delta": {"type": "text", "text": "Lucia: Anh "}, "event_type": "step.delta"}"#,
        #"data: {"index": 1, "delta": {"type": "text", "text": "biết cô ả đó mà."}, "event_type": "step.delta"}"#,
        #"data: {"interaction": {"id": "v1_abc123", "status": "completed", "usage": {"total_tokens": 19}}, "event_type": "interaction.completed"}"#,
        "event: done",
        "data: [DONE]",
    ]
    let added = try stream.map { try sse.feed($0) }
    #expect(added.filter { $0 }.count == 2)
    #expect(sse.text == "Lucia: Anh biết cô ả đó mà.")
    #expect(sse.status == "completed")
}

@Test func geminiErrorsMapToRefusalOrHTTP() {
    var sse = GeminiSSE()
    #expect(throws: AIFailure.self) {
        try sse.feed(#"data: {"error":{"message":"Deadline expired before operation could complete.","code":"gateway_timeout"},"event_type":"error"}"#)
    }
    do {
        _ = try sse.feed(#"data: {"error":{"code":"safety","message":"Request blocked"},"event_type":"error"}"#)
        Issue.record("phải ném lỗi")
    } catch AIFailure.refused {
    } catch { Issue.record("sai loại lỗi: \(error)") }
    #expect(GeminiSSE.isBlock("safety: Request blocked due to safety violations"))
    #expect(!GeminiSSE.isBlock("authentication: API key not valid"))
    #expect(errorMessage(#"{"error": {"code": "not_found", "message": "Model not found"}}"#) == "not_found: Model not found")
}

@Test func geminiRequestBodyMatchesInteractionsAPI() throws {
    let t = GeminiTranslator(apiKey: "k", model: "gemini-3.5-flash-lite", system: "sys")
    let body = try #require(try JSONSerialization.jsonObject(with: t.body(line: "Hold on.", context: [])) as? [String: Any])
    #expect(body["model"] as? String == "gemini-3.5-flash-lite")
    #expect(body["system_instruction"] as? String == "sys")
    #expect((body["input"] as? String)?.hasSuffix("Hold on.") == true)
    #expect(body["stream"] as? Bool == true && body["store"] as? Bool == false)
    #expect((body["generation_config"] as? [String: Any])?["thinking_level"] as? String == "minimal")
    #expect(GeminiTranslator.thinkingLevel("gemini-3.8-flash") == "low") // 3.8 Flash không có minimal
}

@Test func aiOnSkipsMachineTranslationButKeepsStoreHits() {
    typealias R = SubtitlePipeline.Route
    // Bật AI: bản AI trong kho hiện ngay; bản máy trong kho hoặc chưa có → gọi AI.
    #expect(SubtitlePipeline.route(storeTier: 2, aiAvailable: true) == R.store)
    #expect(SubtitlePipeline.route(storeTier: 1, aiAvailable: true) == R.ai)
    #expect(SubtitlePipeline.route(storeTier: nil, aiAvailable: true) == R.ai)
    // Tắt AI / chưa có key: kho câu rồi bản máy, như trước.
    #expect(SubtitlePipeline.route(storeTier: 2, aiAvailable: false) == R.store)
    #expect(SubtitlePipeline.route(storeTier: 1, aiAvailable: false) == R.store)
    #expect(SubtitlePipeline.route(storeTier: nil, aiAvailable: false) == R.machine)
}
