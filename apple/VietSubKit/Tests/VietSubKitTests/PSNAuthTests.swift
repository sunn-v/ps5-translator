import Foundation
import Testing
@testable import VietSubKit

@Test func accountIDIsLittleEndian8Bytes() {
    #expect(PSNAuth.accountIDBytes(0x0102_0304_0506_0708) == Data([8, 7, 6, 5, 4, 3, 2, 1]))
}

@Test func codeOnlyFromRemotePlayRedirect() {
    #expect(PSNAuth.code(fromRedirect: URL(string: "https://remoteplay.dl.playstation.net/remoteplay/redirect?code=abc&cid=1")!) == "abc")
    #expect(PSNAuth.code(fromRedirect: URL(string: "https://remoteplay.dl.playstation.net/remoteplay/redirect?code=")!) == nil)
    #expect(PSNAuth.code(fromRedirect: URL(string: "https://evil.example/remoteplay/redirect?code=abc")!) == nil)
}

@Test func parsesPastedAccountID() {
    let bytes = Data([8, 7, 6, 5, 4, 3, 2, 1])
    #expect(PSNAuth.accountID(parsing: " \(bytes.base64EncodedString())\n") == bytes)
    #expect(PSNAuth.accountID(parsing: String(UInt64(0x0102_0304_0506_0708))) == bytes) // user_id dạng số
    #expect(PSNAuth.accountID(parsing: Data([1, 2, 3]).base64EncodedString()) == nil)   // sai độ dài
    #expect(PSNAuth.accountID(parsing: "not an id") == nil)
}
