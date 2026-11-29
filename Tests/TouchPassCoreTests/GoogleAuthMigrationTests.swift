import XCTest
@testable import TouchPassCore

/// Google Authenticator export QR codes (otpauth-migration://). On November 29, 2026
/// the owner had only such a QR, and «Scan QR Code…» could not read it.
final class GoogleAuthMigrationTests: XCTestCase {
    // Protobuf helpers to build an export the way Google Authenticator does.
    private func varint(_ v: UInt64) -> [UInt8] {
        var v = v, out: [UInt8] = []
        repeat { var b = UInt8(v & 0x7F); v >>= 7; if v != 0 { b |= 0x80 }; out.append(b) } while v != 0
        return out
    }
    private func field(_ n: UInt64, _ v: UInt64) -> [UInt8] { varint(n << 3) + varint(v) }
    private func field(_ n: UInt64, _ d: [UInt8]) -> [UInt8] { varint(n << 3 | 2) + varint(UInt64(d.count)) + d }
    private func entry(secret: [UInt8], name: String, issuer: String, algorithm: UInt64 = 1,
                       digits: UInt64 = 1, type: UInt64 = 2) -> [UInt8] {
        field(1, secret) + field(2, Array(name.utf8)) + field(3, Array(issuer.utf8))
            + field(4, algorithm) + field(5, digits) + field(6, type)
    }
    private func link(_ payload: [UInt8]) -> String {
        let b64 = Data(payload).base64EncodedString()
        return "otpauth-migration://offline?data=" + b64.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
    }
    private let hello: [UInt8] = Array("Hello!".utf8) + [0xDE, 0xAD, 0xBE, 0xEF]  // base32 JBSWY3DPEHPK3PXP

    /// The example export from the format's public write-ups.
    func testKnownExampleLink() throws {
        let batch = try GoogleAuthMigration.parse(
            "otpauth-migration://offline?data=CjEKCkhlbGxvId6tvu8SGEV4YW1wbGU6YWxpY2VAZ29vZ2xlLmNvbRoHRXhhbXBsZSABKAEwAhABGAEgACjr4JKkBg%3D%3D")
        XCTAssertEqual(batch.accounts.count, 1)
        let a = batch.accounts[0]
        XCTAssertEqual(a.account.secret, "JBSWY3DPEHPK3PXP")
        XCTAssertEqual(a.suggestedName, "Example: alice@google.com")
        XCTAssertEqual(a.account.algorithm, .sha1)
        XCTAssertEqual(a.account.digits, 6)
        XCTAssertEqual(batch.batchSize, 1)
        XCTAssertEqual(batch.batchIndex, 0)
    }

    func testSeveralAccountsWithOptionsAndSkips() throws {
        let payload = field(1, entry(secret: hello, name: "alice@example.com", issuer: "GitHub"))
            + field(1, entry(secret: hello, name: "Stripe:bob", issuer: "", algorithm: 2, digits: 2))
            + field(1, entry(secret: hello, name: "old", issuer: "Bank", type: 1))
            + field(1, entry(secret: hello, name: "md5", issuer: "Legacy", algorithm: 4))
            + field(2, 1) + field(3, 3) + field(4, 1)
        let batch = try GoogleAuthMigration.parse(link(payload))
        XCTAssertEqual(batch.accounts.map(\.suggestedName), ["GitHub: alice@example.com", "Stripe: bob"])
        XCTAssertEqual(batch.accounts[0].issuer, "GitHub")
        XCTAssertEqual(batch.accounts[1].account.algorithm, .sha256)
        XCTAssertEqual(batch.accounts[1].account.digits, 8)
        XCTAssertEqual(batch.accounts[1].issuer, "Stripe", "issuer taken from the name when the field is empty")
        XCTAssertEqual(batch.skipped.count, 2)
        XCTAssertTrue(batch.skipped[0].hasPrefix("Bank: old"))
        XCTAssertEqual(batch.batchSize, 3)
        XCTAssertEqual(batch.batchIndex, 1)
    }

    /// Codes match the RFC 6238 SHA-1 vector once imported: the key bytes survive intact.
    func testImportedKeyGivesTheSameCodes() throws {
        let rfcKey = Array("12345678901234567890".utf8)
        let batch = try GoogleAuthMigration.parse(link(field(1, entry(secret: rfcKey, name: "rfc", issuer: ""))))
        let key = try Base32.decode(batch.accounts[0].account.secret)
        XCTAssertEqual(TOTP.code(key: key, time: 59, period: 30, algorithm: .sha1, digits: 6), "287082")
    }

    /// A literal "+" in unencoded base64 reaches URLComponents as a space.
    func testUnencodedPlusSurvives() throws {
        let payload = field(1, entry(secret: [0xFB, 0xEF, 0xFF], name: "plus", issuer: ""))
        let b64 = Data(payload).base64EncodedString()
        XCTAssertTrue(b64.contains("+") || b64.contains("/"))
        let batch = try GoogleAuthMigration.parse("otpauth-migration://offline?data=" + b64)
        XCTAssertEqual(try Base32.decode(batch.accounts[0].account.secret), Data([0xFB, 0xEF, 0xFF]))
    }

    func testBrokenDataThrows() {
        XCTAssertThrowsError(try GoogleAuthMigration.parse("otpauth-migration://offline?data=%%%"))
        XCTAssertThrowsError(try GoogleAuthMigration.parse("otpauth-migration://offline"))
        XCTAssertThrowsError(try GoogleAuthMigration.parse(link([0x0A, 0x40, 0x01])))  // truncated entry
    }
}
