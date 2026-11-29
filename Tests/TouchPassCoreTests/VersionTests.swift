import XCTest
@testable import TouchPassCore

final class VersionTests: XCTestCase {
    func testNumericComparison() {
        XCTAssertTrue(isNewerVersion("1.1.10", than: "1.1.9"))
        XCTAssertTrue(isNewerVersion("1.2", than: "1.1.99"))
        XCTAssertTrue(isNewerVersion("2.0.0", than: "1.9.9"))
        XCTAssertFalse(isNewerVersion("1.1.1", than: "1.1.1"))
        XCTAssertFalse(isNewerVersion("1.1", than: "1.1.0"))
        XCTAssertFalse(isNewerVersion("1.0.16", than: "1.1.1"))
    }

    func testVersionFromReleaseRedirect() {
        XCTAssertEqual(versionFromReleaseLocation("https://github.com/arolus/touchpass/releases/tag/v1.2.3"), "1.2.3")
        XCTAssertNil(versionFromReleaseLocation("https://github.com/arolus/touchpass/releases"))
    }

    /// Each check asks for a fresh URL, so a stale edge cache cannot hide a release.
    func testLatestReleaseURLBustsTheCache() {
        let a = latestReleaseURL(repo: "arolus/touchpass", now: Date(timeIntervalSince1970: 1_800_000_000))
        let b = latestReleaseURL(repo: "arolus/touchpass", now: Date(timeIntervalSince1970: 1_800_000_060))
        XCTAssertEqual(a.absoluteString, "https://github.com/arolus/touchpass/releases/latest?t=1800000000")
        XCTAssertNotEqual(a, b)
        XCTAssertNil(versionFromReleaseLocation("https://github.com/arolus/touchpass/releases/tag/vnext"))
        XCTAssertNil(versionFromReleaseLocation("https://github.com/arolus/touchpass/releases/tag/v1..2"))
    }
}

final class TCCResetTests: XCTestCase {
    // Regression (1.2.0): after switching from an ad-hoc build to the signed
    // one, the old Accessibility toggle stayed "on" for the ad-hoc identity and
    // "Allow…" did not reset it, because signed builds never reset.
    func testSignedButNotGrantedResets() {
        XCTAssertTrue(shouldResetTCCEntry(teamSigned: true, granted: false))
    }

    func testWorkingSignedGrantIsKept() {
        XCTAssertFalse(shouldResetTCCEntry(teamSigned: true, granted: true))
    }

    func testAdHocAlwaysResets() {
        XCTAssertTrue(shouldResetTCCEntry(teamSigned: false, granted: false))
        XCTAssertTrue(shouldResetTCCEntry(teamSigned: false, granted: true))
    }
}
