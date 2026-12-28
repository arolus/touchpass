import JavaScriptCore
import XCTest
@testable import TouchPassCore

final class VideoTests: XCTestCase {
    // MARK: Links

    func testRecognizesVideoPagesAndDropsTracking() {
        let cases: [(String, VideoSite, String?, String)] = [
            ("https://www.youtube.com/watch?v=jNQXAC9IVRw&list=PL1&t=5s", .youtube, "jNQXAC9IVRw", "https://www.youtube.com/watch?v=jNQXAC9IVRw"),
            ("https://youtu.be/jNQXAC9IVRw?si=x", .youtube, "jNQXAC9IVRw", "https://www.youtube.com/watch?v=jNQXAC9IVRw"),
            ("https://m.youtube.com/shorts/BGQWPY4IigY", .youtube, "BGQWPY4IigY", "https://www.youtube.com/watch?v=BGQWPY4IigY"),
            ("https://www.instagram.com/reel/Chunk8-jurw/?igsh=x", .instagram, "Chunk8-jurw", "https://www.instagram.com/reel/Chunk8-jurw/"),
            ("https://www.instagram.com/nba/p/Chunk8-jurw/", .instagram, "Chunk8-jurw", "https://www.instagram.com/p/Chunk8-jurw/"),
            ("https://www.instagram.com/reels/Chunk8-jurw/", .instagram, "Chunk8-jurw", "https://www.instagram.com/reel/Chunk8-jurw/"),
            ("https://www.threads.com/@some.one/post/DhdSmM1HO30?xmt=a", .threads, "DhdSmM1HO30", "https://www.threads.com/@some.one/post/DhdSmM1HO30"),
            ("https://www.threads.net/t/DhdSmM1HO30", .threads, "DhdSmM1HO30", "https://www.threads.com/t/DhdSmM1HO30"),
            ("https://www.facebook.com/reel/1195289147628387", .facebook, "1195289147628387", "https://www.facebook.com/reel/1195289147628387"),
            ("https://www.facebook.com/watch/?v=123456&ref=x", .facebook, "123456", "https://www.facebook.com/watch/?v=123456"),
            ("https://www.facebook.com/page/videos/some-title/123456/", .facebook, "123456", "https://www.facebook.com/page/videos/some-title/123456/"),
            ("https://www.facebook.com/share/r/AbCdEf/", .facebook, nil, "https://www.facebook.com/share/r/AbCdEf/"),
        ]
        for (text, site, id, url) in cases {
            let link = VideoLink(text)
            XCTAssertEqual(link?.site, site, text)
            XCTAssertEqual(link?.id, id, text)
            XCTAssertEqual(link?.url.absoluteString, url, text)
        }
    }

    func testRefusesFeedsProfilesAndLookalikes() {
        for text in ["https://www.youtube.com/", "https://www.youtube.com/@channel", "https://www.instagram.com/nba/",
                     "https://www.threads.com/@nba", "https://www.facebook.com/", "https://www.facebook.com/watch/",
                     "https://youtube.com.evil.com/watch?v=jNQXAC9IVRw", "https://evilyoutube.com/watch?v=jNQXAC9IVRw",
                     "https://www.youtube.com@evil.com/watch?v=jNQXAC9IVRw", "file:///watch?v=jNQXAC9IVRw",
                     "https://www.youtube.com/watch?v=--exec%20rm", "https://example.com/", "", "--help"] {
            XCTAssertNil(VideoLink(text), text)
        }
    }

    func testDirectLinksOnlyFromMetaServers() {
        XCTAssertTrue(VideoLink.isMediaURL(URL(string: "https://instagram.ftas4-1.fna.fbcdn.net/o1/v/a.mp4")!))
        XCTAssertTrue(VideoLink.isMediaURL(URL(string: "https://scontent.cdninstagram.com/a.mp4")!))
        for text in ["http://a.fbcdn.net/a", "https://fbcdn.net.evil.com/a", "https://evilfbcdn.net/a", "file:///etc/passwd", "https://localhost/a"] {
            XCTAssertFalse(VideoLink.isMediaURL(URL(string: text)!), text)
        }
    }

    // MARK: Formats

    private func format(_ id: String, ext: String = "mp4", v: String?, a: String?, _ more: [String: Any] = [:]) -> [String: Any] {
        var f: [String: Any] = ["format_id": id, "ext": ext, "protocol": "https"]
        f["vcodec"] = v ?? NSNull()
        f["acodec"] = a ?? NSNull()
        return f.merging(more) { $1 }
    }

    func testYouTubeTakesBestH264AndOriginalSound() {
        let info: [String: Any] = ["formats": [
            format("139", ext: "m4a", v: "none", a: "mp4a.40.5", ["quality": 2, "language_preference": 10]),
            format("140-dub", ext: "m4a", v: "none", a: "mp4a.40.2", ["quality": 3, "language_preference": -1]),
            format("140", ext: "m4a", v: "none", a: "mp4a.40.2", ["quality": 3, "language_preference": 10]),
            format("251", ext: "webm", v: "none", a: "opus", ["quality": 3, "language_preference": 10]),
            format("18", v: "avc1.42001E", a: "mp4a.40.2", ["height": 360]),
            format("136", v: "avc1.4D401F", a: "none", ["height": 720]),
            format("299", v: "avc1.64002A", a: "none", ["height": 1080]),
            format("312", v: "avc1.64002A", a: "none", ["height": 1080, "tbr": 9999, "protocol": "m3u8_native"]),
            format("401", v: "av01.0.13M.08", a: "none", ["height": 2160]),
        ]]
        XCTAssertEqual(VideoFormats.pick(info), VideoPick(video: "299", audio: "140"))
    }

    func testFacebookTakesTheWholeFile() {
        let info: [String: Any] = ["formats": [
            format("a", ext: "m4a", v: "none", a: "mp4a.40.5"),
            format("sd", v: nil, a: nil, ["quality": -3]),
            format("hd", v: nil, a: nil, ["quality": -2]),
            format("dash", v: "av01.0.04M.08", a: "none", ["height": 848]),
        ]]
        XCTAssertEqual(VideoFormats.pick(info), VideoPick(video: "hd", audio: nil))
    }

    func testSilentVideoAndNothingUsable() {
        XCTAssertEqual(VideoFormats.pick(["formats": [
            format("0", v: nil, a: "none"), format("dash", v: "avc1.64001F", a: "none", ["height": 1280]),
        ]]), VideoPick(video: "dash", audio: nil))
        XCTAssertNil(VideoFormats.pick(["formats": [format("1", ext: "webm", v: "vp9", a: "opus")]]))
        XCTAssertNil(VideoFormats.pick([:]))
    }

    // MARK: Threads

    /// A post page also carries replies and related posts with their own videos.
    private let threadsPage = """
    <html><script type="application/json" data-sjs>{"a":"video_versions"}</script>
    <script type="application/json" data-sjs>{"require":[{"relatedPosts":[{"code":"OTHER123","video_versions":[{"url":"https://x.fbcdn.net/other.mp4"}]}],
    "data":{"media":{"code":"DhdSmM1HO30","carousel_media":null,"video_versions":[{"type":101,"url":"https://x.fbcdn.net/mine.mp4?a=1\\u0026b=2"},{"url":"https://x.fbcdn.net/second.mp4"}]}}},
    {"code":"ALBUM123","video_versions":null,"carousel_media":[{"video_versions":[{"url":"https://x.fbcdn.net/1.mp4"}]},{"video_versions":null},{"video_versions":[{"url":"https://x.fbcdn.net/2.mp4"}]}]},
    {"code":"PHOTO123","video_versions":null,"carousel_media":null}]}</script></html>
    """

    func testThreadsTakesOnlyTheRequestedPost() {
        func urls(_ code: String) -> [String] {
            VideoFormats.threadsVideos(html: threadsPage, code: code).map(\.absoluteString)
        }
        XCTAssertEqual(urls("DhdSmM1HO30"), ["https://x.fbcdn.net/mine.mp4?a=1&b=2"])
        XCTAssertEqual(urls("ALBUM123"), ["https://x.fbcdn.net/1.mp4", "https://x.fbcdn.net/2.mp4"])
        XCTAssertEqual(urls("PHOTO123"), [])
        XCTAssertEqual(urls("MISSING1"), [])
    }

    // MARK: Names and small parsers

    func testFileNames() {
        let tube = VideoLink("https://youtu.be/jNQXAC9IVRw")!, threads = VideoLink("https://www.threads.com/@nba/post/DhdSmM1HO30")!
        XCTAssertEqual(VideoFormats.fileName(link: tube, title: "../a/b:c\n d", author: nil), "a b c d.mp4")
        XCTAssertEqual(VideoFormats.fileName(link: threads, title: "junk", author: "nba", part: 2), "Threads nba DhdSmM1HO30 (2).mp4")
        XCTAssertLessThan(VideoFormats.fileName(link: tube, title: String(repeating: "я", count: 400), author: nil).utf8.count, 255)
        XCTAssertEqual(VideoFormats.freeName("a.mp4") { ["a.mp4", "a 2.mp4"].contains($0) }, "a 3.mp4")
    }

    func testChecksumProgressAndErrors() {
        let sum = String(repeating: "ab", count: 32)
        XCTAssertEqual(VideoFormats.checksum(of: "yt-dlp_macos.zip", in: "\(sum)  yt-dlp_macos.zip.sig\n\(sum)  yt-dlp_macos.zip\n"), sum)
        XCTAssertNil(VideoFormats.checksum(of: "yt-dlp_macos", in: "\(sum)  yt-dlp_macos.zip"))
        XCTAssertEqual(VideoFormats.progress("TP 50/200"), 0.25)
        XCTAssertEqual(VideoFormats.progress("TP 50/200.0"), 0.25)
        XCTAssertNil(VideoFormats.progress("TP 50/NA"))
        XCTAssertNil(VideoFormats.progress("[download] 5%"))
        XCTAssertEqual(VideoFormats.explain("ERROR: [Instagram] x: Requested content is not available, rate-limit reached or login required"),
                       "The site shows this video only to signed-in people.")
        XCTAssertEqual(VideoFormats.explain("ERROR: [youtube] x: Video unavailable"), "Video unavailable")
    }

    // MARK: Inbox

    func testInboxDeliversOnceInOrderAndForgetsStaleRequests() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let inbox = VideoInbox(folder: folder), now = Date()
        XCTAssertEqual(inbox.status().state, .idle)
        XCTAssertEqual(inbox.take(), [])
        try inbox.send(VideoRequest(action: .cancel, date: now))
        try inbox.send(VideoRequest(action: .download, url: "https://youtu.be/jNQXAC9IVRw", media: ["x"], date: now.addingTimeInterval(-5)))
        try inbox.send(VideoRequest(action: .download, url: "old", date: now.addingTimeInterval(-600)))
        XCTAssertEqual(inbox.take(now: now).map(\.action), [.download, .cancel])
        XCTAssertEqual(inbox.take(now: now), [])
        inbox.write(VideoStatus(state: .working, message: "m", progress: 0.5))
        XCTAssertEqual(inbox.status().progress, 0.5)
    }

    // MARK: The extension's scripts

    private func script(_ name: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("SafariExtension/Resources/\(name)"), encoding: .utf8)
    }

    /// `readMedia` in a page made of the given JSON scripts, optionally with an answer to fetch().
    private func readMedia(_ site: String, _ id: String, scripts: [String], answer: String? = nil) throws -> [String] {
        let js = JSContext()!
        var thrown: String?
        js.exceptionHandler = { thrown = $1?.toString() }
        js.setObject(scripts, forKeyedSubscript: "SCRIPTS" as NSString)
        js.setObject(answer ?? NSNull(), forKeyedSubscript: "ANSWER" as NSString)
        js.evaluateScript("""
        var asked = null, result = null;
        const document = { querySelectorAll: () => SCRIPTS.map((textContent) => ({ textContent })) };
        const location = { href: "x" };
        const fetch = async (url) => { asked = url; if (!ANSWER) throw new Error("offline"); return { ok: true, json: async () => JSON.parse(ANSWER) }; };
        """)
        js.evaluateScript(try script("page.js"))
        js.evaluateScript("readMedia('\(site)', '\(id)').then((r) => { result = r; })")
        XCTAssertNil(thrown)
        if id == "Chunk8-jurw" { XCTAssertEqual(js.evaluateScript("asked").toString(), "/api/v1/media/2913440072144448240/info/") }
        return js.evaluateScript("result").toArray() as? [String] ?? []
    }

    func testPageScriptReadsOnlyThisPost() throws {
        let threads = #"{"related":{"code":"OTHER123","video_versions":[{"url":"https://x.fbcdn.net/o.mp4"}]},"media":{"code":"DhdSmM1HO30","video_versions":[{"url":"https://x.fbcdn.net/m.mp4"}]}}"#
        XCTAssertEqual(try readMedia("Threads", "DhdSmM1HO30", scripts: ["{", threads]), ["https://x.fbcdn.net/m.mp4"])
        let facebook = #"{"list":[{"id":"111","v":{"browser_native_hd_url":"https://x.fbcdn.net/1.mp4"}},{"id":"222","v":{"browser_native_hd_url":null,"browser_native_sd_url":"https://x.fbcdn.net/2.mp4"}}]}"#
        XCTAssertEqual(try readMedia("Facebook", "222", scripts: [facebook]), ["https://x.fbcdn.net/2.mp4"])
        XCTAssertEqual(try readMedia("Facebook", "333", scripts: [facebook + " "]), [])
        let evil = #"{"code":"DhdSmM1HO30","video_versions":[{"url":"https://evil.com/.fbcdn.net/m.mp4"}]}"#
        XCTAssertEqual(try readMedia("Threads", "DhdSmM1HO30", scripts: [evil]), [])
    }

    func testPageScriptAsksInstagramForThePost() throws {
        let answer = #"{"items":[{"code":"Chunk8-jurw","video_versions":[{"url":"https://x.cdninstagram.com/m.mp4"}]}]}"#
        XCTAssertEqual(try readMedia("Instagram", "Chunk8-jurw", scripts: [], answer: answer), ["https://x.cdninstagram.com/m.mp4"])
        XCTAssertEqual(try readMedia("Instagram", "Other-Post1", scripts: [], answer: answer), [])
    }

    func testPopupView() throws {
        let js = JSContext()!
        js.evaluateScript(try script("popup.js"))
        func view(_ answer: String, _ waited: String = "null") -> [String: Any] {
            js.evaluateScript("view(\(answer), \(waited))").toDictionary() as? [String: Any] ?? [:]
        }
        XCTAssertEqual(view("{state:'idle'}")["download"] as? Bool, false)
        XCTAssertEqual(view("{state:'idle',site:'Threads'}")["message"] as? String, "From Threads to Downloads")
        let working = view("{state:'working',site:'Threads',current:true,message:'Downloading…',waiting:0,progress:0.4}")
        XCTAssertEqual(working["bar"] as? Double, 0.4)
        XCTAssertEqual(working["download"] as? Bool, false)
        XCTAssertEqual(working["cancel"] as? Bool, true)
        // Another tab's result says nothing about this page.
        XCTAssertEqual(view("{state:'failed',site:'Threads',current:false,message:'x'}")["message"] as? String, "From Threads to Downloads")
        XCTAssertEqual(view("{state:'done',site:'Threads',current:true,message:'a.mp4'}")["reveal"] as? Bool, true)
        // A finished earlier download must not look like the answer to a new click.
        XCTAssertEqual(view("{state:'done',site:'Threads',current:true,message:'a.mp4'}", "500")["message"] as? String, "Starting…")
        XCTAssertEqual(view("{state:'idle',site:'Threads'}", "20000")["poll"] as? Bool, false)
    }
}
