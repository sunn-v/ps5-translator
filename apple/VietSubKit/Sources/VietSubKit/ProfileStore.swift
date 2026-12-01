import Foundation

/// Hồ sơ game: bản người dùng sửa (~/Library/Application Support/VietSub/profiles/<id>.yaml) nếu có,
/// không thì bản đóng gói trong app. Đọc lại mỗi lần mở cửa sổ stream nên sửa xong không cần build lại.
// shortcut: bản người dùng đã tạo thì không nhận bản cập nhật từ app nữa; trộn hai bản khi hồ sơ có người khác sửa.
public enum ProfileStore {
    public static let defaultID = "gta6"

    public static func userURL(id: String = defaultID) -> URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("VietSub/profiles/\(id).yaml")
    }

    /// Bản đang dùng + lỗi đọc (nếu bản người dùng sai cú pháp thì báo và lùi về bản đóng gói).
    public static func load(id: String = defaultID, bundled: URL?) -> (profile: Profile?, error: String?) {
        let user = userURL(id: id)
        if let text = try? String(contentsOf: user, encoding: .utf8) {
            do { return (try parseProfile(yaml: text), nil) } catch {
                let fallback = bundled.flatMap { try? parseProfile(yaml: String(contentsOf: $0, encoding: .utf8)) }
                return (fallback, "Hồ sơ \(user.lastPathComponent) lỗi, đang dùng bản gốc: \(error)")
            }
        }
        return (bundled.flatMap { try? parseProfile(yaml: String(contentsOf: $0, encoding: .utf8)) }, nil)
    }

    /// Tạo bản người dùng từ bản đóng gói nếu chưa có, trả URL để mở bằng trình soạn thảo.
    public static func ensureUserCopy(id: String = defaultID, bundled: URL?) throws -> URL {
        let user = userURL(id: id)
        if !FileManager.default.fileExists(atPath: user.path), let bundled {
            try FileManager.default.createDirectory(at: user.deletingLastPathComponent(), withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: bundled, to: user)
        }
        return user
    }

    // Nhãn người nói chưa khai báo trong `characters`, lưu theo thứ tự gặp (UserDefaults, mỗi dòng một nhãn).
    public static func unknownSpeakersKey(id: String = defaultID) -> String { "unknownSpeakers.\(id)" }

    static func noteSpeaker(_ label: String, profileID: String) {
        let key = unknownSpeakersKey(id: profileID)
        var list = (UserDefaults.standard.string(forKey: key) ?? "").split(separator: "\n").map(String.init)
        guard !list.contains(where: { $0.caseInsensitiveCompare(label) == .orderedSame }) else { return }
        list.append(label)
        UserDefaults.standard.set(list.suffix(50).joined(separator: "\n"), forKey: key)
    }

    /// Mẫu YAML dán vào `characters:` cho các nhãn mới gặp.
    public static func yamlStub(for labels: [String]) -> String {
        labels.map { "  \($0):\n    gender: male # hoặc female; nhóm/vai chung thì thay bằng group: true\n    about: \"\"" }
            .joined(separator: "\n")
    }
}
