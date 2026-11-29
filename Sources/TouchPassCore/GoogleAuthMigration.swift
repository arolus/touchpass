// Google Authenticator export ("Transfer accounts" → "Export accounts"): one or
// more QR codes, each an otpauth-migration://offline?data=<base64> link whose
// data is a protobuf MigrationPayload. Only the fields TouchPass needs are read:
//
//   MigrationPayload { repeated OtpParameters otp_parameters = 1;
//                      int32 version = 2; int32 batch_size = 3; int32 batch_index = 4; }
//   OtpParameters    { bytes secret = 1; string name = 2; string issuer = 3;
//                      Algorithm algorithm = 4;   // 0 unspecified, 1 SHA1, 2 SHA256, 3 SHA512, 4 MD5
//                      DigitCount digits = 5;     // 0 unspecified, 1 six, 2 eight
//                      OtpType type = 6;          // 0 unspecified, 1 HOTP, 2 TOTP
//                      int64 counter = 7; }
//
// Added November 29, 2026: the owner had only the export QR from Google
// Authenticator, and «Scan QR Code…» could not read it.

import Foundation

/// One account from the export, ready to save.
public struct MigratedAccount: Equatable, Sendable {
    public var account: OTPAccount
    public var issuer: String?
    public var accountName: String?

    /// "Issuer: account", like OTPAuthURI.suggestedName.
    public var suggestedName: String {
        switch (issuer, accountName) {
        case let (i?, a?) where !i.isEmpty && !a.isEmpty: return "\(i): \(a)"
        case let (i?, _) where !i.isEmpty: return i
        case let (_, a?) where !a.isEmpty: return a
        default: return "Account"
        }
    }
}

public struct MigrationBatch: Equatable, Sendable {
    public var accounts: [MigratedAccount]
    /// Accounts that cannot become TOTP accounts (HOTP, MD5…): name and reason.
    public var skipped: [String]
    /// The export is split into batchSize QR codes; this is number batchIndex + 1.
    public var batchIndex: Int
    public var batchSize: Int
}

public enum GoogleAuthMigration {
    public static func looksLikeURI(_ s: String) -> Bool {
        s.trimmingCharacters(in: .whitespacesAndNewlines).lowercased().hasPrefix("otpauth-migration://")
    }

    public static func parse(_ uri: String) throws -> MigrationBatch {
        let raw = uri.trimmingCharacters(in: .whitespacesAndNewlines)
        guard looksLikeURI(raw), let comps = URLComponents(string: raw),
              var data = comps.queryItems?.first(where: { $0.name == "data" })?.value, !data.isEmpty else {
            throw OTPError.unsupported("not a Google Authenticator export link")
        }
        // URLComponents turns a literal "+" into a space; base64 may also arrive URL-safe and unpadded.
        data = data.replacingOccurrences(of: " ", with: "+")
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while data.count % 4 != 0 { data += "=" }
        guard let bytes = Data(base64Encoded: data) else {
            throw OTPError.unsupported("the export data is not valid base64")
        }

        var batch = MigrationBatch(accounts: [], skipped: [], batchIndex: 0, batchSize: 1)
        var reader = ProtoReader(bytes)
        while let (field, value) = try reader.next() {
            switch (field, value) {
            case (1, .bytes(let entry)): try add(entry, to: &batch)
            case (3, .varint(let n)): batch.batchSize = max(1, Int(n))
            case (4, .varint(let n)): batch.batchIndex = Int(n)
            default: break
            }
        }
        return batch
    }

    private static func add(_ entry: Data, to batch: inout MigrationBatch) throws {
        var secret = Data(), name = "", issuer = ""
        var algorithm: UInt64 = 0, digits: UInt64 = 0, type: UInt64 = 0
        var reader = ProtoReader(entry)
        while let (field, value) = try reader.next() {
            switch (field, value) {
            case (1, .bytes(let d)): secret = d
            case (2, .bytes(let d)): name = String(decoding: d, as: UTF8.self)
            case (3, .bytes(let d)): issuer = String(decoding: d, as: UTF8.self)
            case (4, .varint(let n)): algorithm = n
            case (5, .varint(let n)): digits = n
            case (6, .varint(let n)): type = n
            default: break
            }
        }

        // The name is "Issuer:account" or just "account", as in an otpauth label.
        var accountName: String? = name.isEmpty ? nil : name
        var labelIssuer: String?
        if let colon = name.firstIndex(of: ":") {
            labelIssuer = String(name[..<colon]).trimmingCharacters(in: .whitespaces)
            accountName = String(name[name.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        }
        let finalIssuer = issuer.isEmpty ? labelIssuer : issuer
        let display = MigratedAccount(account: OTPAccount.placeholder, issuer: finalIssuer,
                                      accountName: accountName).suggestedName

        if type == 1 { batch.skipped.append("\(display): counter-based (HOTP), not supported"); return }
        let algo: OTPAlgorithm
        switch algorithm {
        case 0, 1: algo = .sha1
        case 2: algo = .sha256
        case 3: algo = .sha512
        default: batch.skipped.append("\(display): MD5 codes, not supported"); return
        }
        guard !secret.isEmpty else { batch.skipped.append("\(display): no key in the export"); return }
        let account = try OTPAccount(secret: Base32.encode(secret), algorithm: algo,
                                     digits: digits == 2 ? 8 : 6, period: 30, issuer: finalIssuer)
        batch.accounts.append(MigratedAccount(account: account, issuer: finalIssuer, accountName: accountName))
    }
}

extension OTPAccount {
    /// Only for building a display name before the real account exists.
    static let placeholder = try! OTPAccount(secret: "AAAAAAAA")
}

// MARK: - Minimal protobuf reader

private enum ProtoValue {
    case varint(UInt64)
    case bytes(Data)
    case skipped
}

private struct ProtoReader {
    private let bytes: [UInt8]
    private var pos = 0

    init(_ data: Data) { bytes = [UInt8](data) }

    private mutating func varint() throws -> UInt64 {
        var result: UInt64 = 0, shift: UInt64 = 0
        while true {
            guard pos < bytes.count, shift < 64 else { throw OTPError.unsupported("truncated export data") }
            let b = bytes[pos]; pos += 1
            result |= UInt64(b & 0x7F) << shift
            if b & 0x80 == 0 { return result }
            shift += 7
        }
    }

    /// The next (field number, value), or nil at the end.
    mutating func next() throws -> (Int, ProtoValue)? {
        guard pos < bytes.count else { return nil }
        let key = try varint()
        let field = Int(key >> 3)
        switch key & 7 {
        case 0: return (field, .varint(try varint()))
        case 1: try skip(8); return (field, .skipped)
        case 2:
            let len = Int(try varint())
            guard len >= 0, pos + len <= bytes.count else { throw OTPError.unsupported("truncated export data") }
            defer { pos += len }
            return (field, .bytes(Data(bytes[pos..<pos + len])))
        case 5: try skip(4); return (field, .skipped)
        default: throw OTPError.unsupported("unexpected export data")
        }
    }

    private mutating func skip(_ n: Int) throws {
        guard pos + n <= bytes.count else { throw OTPError.unsupported("truncated export data") }
        pos += n
    }
}
