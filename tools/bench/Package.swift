// swift-tools-version: 6.0
// Chạy pipeline phụ đề (đúng SubtitleScanner của app) trên video quay sẵn, chấm theo file .srt đáp án.
import PackageDescription

let package = Package(
    name: "bench",
    platforms: [.macOS(.v15)],
    dependencies: [.package(path: "../../apple/VietSubKit")],
    targets: [.executableTarget(name: "bench", dependencies: [.product(name: "VietSubKit", package: "VietSubKit")])],
    swiftLanguageModes: [.v5] // script dòng lệnh dùng biến top-level, không cần kiểm concurrency chặt
)
