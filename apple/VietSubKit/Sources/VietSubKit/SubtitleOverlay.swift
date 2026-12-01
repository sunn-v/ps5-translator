import AppKit
import AVFoundation
import SwiftUI

/// Khoá @AppStorage dùng chung cho overlay và màn cài đặt.
public enum SubtitleStyle {
    public static let fontSizeKey = "subtitleFontSize"     // pt ở 1080p, co giãn theo cỡ video
    public static let backgroundKey = "subtitleBackground" // độ đậm nền 0..1 (che chữ Anh của game)
    public static let offsetKey = "subtitleOffset"         // dời lên/xuống, tỉ lệ chiều cao video
}

/// Vẽ bản dịch đè lên đúng chỗ phụ đề gốc (giữa vùng ROI), hoặc khung chỉnh ROI khi `editing`.
public struct SubtitleOverlay: View {
    @Bindable var pipeline: SubtitlePipeline
    @Binding var editing: Bool
    @AppStorage(SubtitleStyle.fontSizeKey) private var fontSize = 36.0
    @AppStorage(SubtitleStyle.backgroundKey) private var background = 0.85
    @AppStorage(SubtitleStyle.offsetKey) private var offset = 0.0

    public init(pipeline: SubtitlePipeline, editing: Binding<Bool>) {
        self.pipeline = pipeline
        _editing = editing
    }

    public var body: some View {
        GeometryReader { geo in
            // Video giữ tỉ lệ 16:9 (PS5 luôn 16:9) giữa view, giống videoGravity .resizeAspect.
            let video = AVMakeRect(aspectRatio: CGSize(width: 16, height: 9), insideRect: CGRect(origin: .zero, size: geo.size))
            let roi = rect(pipeline.roi, in: video)
            ZStack(alignment: .topLeading) {
                if editing {
                    ROIEditor(roi: $pipeline.roi, video: video)
                } else if let vi = pipeline.current?.vi {
                    Text(vi)
                        .font(.system(size: fontSize * video.height / 1080, weight: .semibold))
                        .multilineTextAlignment(.center)
                        .foregroundStyle(.white)
                        .padding(.horizontal, 14).padding(.vertical, 6)
                        .background(.black.opacity(background), in: .rect(cornerRadius: 6))
                        .frame(maxWidth: roi.width)
                        .position(x: roi.midX, y: roi.midY + offset * video.height)
                        .accessibilityLabel("Phụ đề: \(vi)")
                }
                if !editing {
                    // Chế độ dịch màn hình: mỗi khối chữ (tin nhắn, mục menu) một bản dịch đè đúng chỗ.
                    ForEach(pipeline.screenBlocks.filter { $0.vi != nil }) { b in
                        let r = frameRect(b.rect, in: video)
                        Text(b.vi ?? "")
                            .font(.system(size: max(9, b.lineHeight * video.height * 0.78), weight: .medium))
                            .minimumScaleFactor(0.6)
                            .foregroundStyle(.white)
                            .padding(.horizontal, 3).padding(.vertical, 1)
                            .frame(width: r.width + 6, alignment: .leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .background(.black.opacity(0.88), in: .rect(cornerRadius: 3))
                            .offset(x: r.minX - 3, y: r.minY - 1)
                            .accessibilityLabel("Bản dịch: \(b.vi ?? "")")
                    }
                    if pipeline.screenMode, pipeline.screenBlocks.isEmpty {
                        Text("Đang đọc màn hình…").font(.caption).padding(6)
                            .background(.black.opacity(0.7), in: .rect(cornerRadius: 4)).foregroundStyle(.white)
                            .offset(x: video.maxX - 140, y: video.minY + 8)
                    }
                }
                if let err = pipeline.translationError {
                    Text(err).font(.caption).padding(6).background(.red.opacity(0.8), in: .rect(cornerRadius: 4))
                        .foregroundStyle(.white).padding(8)
                }
            }
        }
        .allowsHitTesting(editing)
    }
}

/// Khung tỉ lệ 0..1 (gốc trên-trái) của khung hình → toạ độ trong view.
private func frameRect(_ r: CGRect, in video: CGRect) -> CGRect {
    CGRect(x: video.minX + r.minX * video.width, y: video.minY + r.minY * video.height,
           width: r.width * video.width, height: r.height * video.height)
}

private func rect(_ r: SubtitleROI, in video: CGRect) -> CGRect {
    CGRect(x: video.minX + r.x * video.width, y: video.minY + r.y * video.height,
           width: r.w * video.width, height: r.h * video.height)
}

/// Kéo khung để dời vùng phụ đề, kéo chấm vàng góc dưới-phải để đổi cỡ. Đổi là áp dụng ngay.
private struct ROIEditor: View {
    @Binding var roi: SubtitleROI
    let video: CGRect
    @State private var dragStart: SubtitleROI?

    var body: some View {
        let r = rect(roi, in: video)
        ZStack(alignment: .topLeading) {
            Rectangle()
                .fill(.yellow.opacity(0.15))
                .border(.yellow, width: 2)
                .frame(width: r.width, height: r.height)
                .position(x: r.midX, y: r.midY)
                .gesture(drag { s, t in
                    SubtitleROI(x: clamp(s.x + t.width / video.width, 0, 1 - s.w),
                                y: clamp(s.y + t.height / video.height, 0, 1 - s.h), w: s.w, h: s.h)
                })
                .accessibilityLabel("Vùng phụ đề")
            Circle()
                .fill(.yellow)
                .frame(width: 18, height: 18)
                .position(x: r.maxX, y: r.maxY)
                .gesture(drag { s, t in
                    SubtitleROI(x: s.x, y: s.y, w: clamp(s.w + t.width / video.width, 0.1, 1 - s.x),
                                h: clamp(s.h + t.height / video.height, 0.05, 1 - s.y))
                })
                .accessibilityLabel("Đổi cỡ vùng phụ đề")
            Text("Kéo khung vàng trùm lên dòng phụ đề của game · kéo chấm vàng để đổi cỡ")
                .font(.callout).padding(6).background(.black.opacity(0.7), in: .rect(cornerRadius: 4))
                .foregroundStyle(.white)
                .position(x: r.midX, y: max(r.minY - 20, video.minY + 14))
        }
    }

    private func drag(_ update: @escaping (SubtitleROI, CGSize) -> SubtitleROI) -> some Gesture {
        DragGesture()
            .onChanged { v in
                let start = dragStart ?? roi
                dragStart = start
                roi = update(start, v.translation)
            }
            .onEnded { _ in dragStart = nil }
    }

    private func clamp(_ v: Double, _ lo: Double, _ hi: Double) -> Double { min(max(v, lo), hi) }
}

/// Cỡ chữ, độ đậm nền, vị trí phụ đề và dịch AI (màn Cài đặt ⌘,).
public struct SubtitleSettingsView: View {
    @AppStorage(SubtitleStyle.fontSizeKey) private var fontSize = 36.0
    @AppStorage(SubtitleStyle.backgroundKey) private var background = 0.85
    @AppStorage(SubtitleStyle.offsetKey) private var offset = 0.0
    @AppStorage(AISettings.enabledKey) private var aiEnabled = false
    @AppStorage(AIProvider.key) private var provider = AIProvider.claude
    @AppStorage(AIProvider.claude.modelKey) private var claudeModel = ClaudeTranslator.models[0]
    @AppStorage(AIProvider.gemini.modelKey) private var geminiModel = GeminiTranslator.models[0]
    @State private var keyInput = ""
    @State private var keyChanges = 0 // đổi để vẽ lại trạng thái key sau khi lưu/xoá
    @State private var keyError: String?

    @AppStorage(ProfileStore.unknownSpeakersKey()) private var unknownSpeakers = ""
    @State private var profileMessage: String?
    private let bundledProfile: URL?

    /// `bundledProfile`: hồ sơ đóng gói trong app (để tạo bản người dùng sửa).
    public init(bundledProfile: URL? = nil) {
        self.bundledProfile = bundledProfile
    }

    private var speakers: [String] { unknownSpeakers.split(separator: "\n").map(String.init) }

    private var hasKey: Bool {
        _ = keyChanges
        return Keychain.read(provider.keyAccount) != nil
    }

    public var body: some View {
        Form {
            Section("Phụ đề") {
                Slider(value: $fontSize, in: 20...72, step: 2) { Text("Cỡ chữ: \(Int(fontSize))") }
                Slider(value: $background, in: 0...1) { Text("Nền: \(Int(background * 100))%") }
                Slider(value: $offset, in: -0.3...0.1, step: 0.01) { Text("Dời lên/xuống: \(Int(offset * 100))%") }
                Button("Mặc định") { (fontSize, background, offset) = (36, 0.85, 0) }
            }
            Section("Dịch AI (T2)") {
                Toggle("Dịch bằng AI (không hiện bản dịch máy trước)", isOn: $aiEnabled)
                Picker("Nhà cung cấp", selection: $provider) {
                    ForEach(AIProvider.allCases, id: \.self) { Text($0.displayName).tag($0) }
                }
                .pickerStyle(.segmented)
                Picker("Model", selection: provider == .claude ? $claudeModel : $geminiModel) {
                    ForEach(provider.models, id: \.self) { Text($0).tag($0) }
                }
                if hasKey {
                    HStack {
                        Text("Đã lưu \(provider.displayName) API key trong Keychain").foregroundStyle(.secondary)
                        Spacer()
                        Button("Xoá key") { Keychain.delete(provider.keyAccount); keyChanges += 1 }
                    }
                } else {
                    SecureField("\(provider.displayName) API key", text: $keyInput)
                    Button("Lưu key") { saveKey() }.disabled(keyInput.isEmpty)
                }
                if let keyError { Text(keyError).foregroundStyle(.red) }
                Text("Mỗi câu mới gửi lên \(provider.displayName) API (tính phí theo tài khoản của bạn); câu đã có bản AI trong kho thì hiện ngay, không gửi lại. AI lỗi hoặc chưa có key thì tự dùng bản dịch máy.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Nhân vật") {
                if speakers.isEmpty {
                    Text("Chưa gặp nhân vật nào ngoài hồ sơ.").foregroundStyle(.secondary)
                } else {
                    Text("Mới gặp, chưa khai báo: \(speakers.joined(separator: ", "))")
                    Text("Thêm giới tính + quan hệ vào hồ sơ để AI xưng hô đúng; bản AI cũ sẽ tự được dịch lại.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack {
                    Button("Mở hồ sơ game") { openProfile() }
                    if !speakers.isEmpty {
                        Button("Chép mẫu YAML") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(ProfileStore.yamlStub(for: speakers), forType: .string)
                            profileMessage = "Đã chép, dán vào mục characters: trong hồ sơ."
                        }
                        Button("Xoá danh sách") { unknownSpeakers = "" }
                    }
                }
                if let profileMessage { Text(profileMessage).font(.caption).foregroundStyle(.secondary) }
                if let err = ProfileStore.load(bundled: bundledProfile).error {
                    Text(err).font(.caption).foregroundStyle(.red)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460)
        .onChange(of: provider) { keyInput = ""; keyError = nil }
    }

    private func openProfile() {
        do {
            NSWorkspace.shared.open(try ProfileStore.ensureUserCopy(bundled: bundledProfile))
            profileMessage = "Sửa xong, đóng rồi mở lại cửa sổ stream để áp dụng."
        } catch {
            profileMessage = "Không mở được hồ sơ: \(error)"
        }
    }

    private func saveKey() {
        do {
            try Keychain.write(provider.keyAccount, Data(keyInput.trimmingCharacters(in: .whitespacesAndNewlines).utf8))
            keyInput = ""
            keyChanges += 1
            keyError = nil
        } catch {
            keyError = "\(error)"
        }
    }
}
