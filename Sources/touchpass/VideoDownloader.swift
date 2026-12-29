// Saves the video of a YouTube / Instagram / Threads / Facebook page to Downloads.
//
// The Safari popup leaves a request in the shared app group folder (VideoInbox);
// this side does the work. Threads posts are read here; the rest is yt-dlp's job.
//
// TouchPass holds passwords and has Accessibility, and yt-dlp is third-party code
// that parses hostile input. So it never runs with this app's rights:
//   • it is spawned "disclaimed": macOS treats it as its own app, without the
//     Accessibility and Screen Recording grants of TouchPass;
//   • it runs in a sandbox that cannot read the home folder or the clipboard and can
//     write only to its own working folder. TouchPass moves the finished file.
// yt-dlp and deno (YouTube needs a JavaScript engine) are fetched from their GitHub
// releases on first use and checked against the published SHA-256 sums.

import AppKit
import AVFoundation
import Foundation
import TouchPassCore
import UserNotifications
import VideoToolbox

struct VideoError: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
    static let canceled = VideoError("Canceled.")
}

final class VideoDownloader {
    private let inbox: VideoInbox?
    /// nil: Downloads.
    private let folder: URL?
    private let queue = DispatchQueue(label: "com.arsidian.touchpass.video", qos: .userInitiated)
    private let lock = NSLock()
    private var waiting = 0
    private var active = false
    private var canceled = false
    private var child: pid_t = 0
    private var fetch: URLSessionTask?
    private var lastFile: URL?
    private var status = VideoStatus(state: .idle)
    private var lastWrite = Date.distantPast
    /// The command line prints progress instead of serving the popup.
    var onStatus: ((VideoStatus) -> Void)?

    static let home = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("TouchPass/video", isDirectory: true)

    init(inbox: VideoInbox?, folder: URL? = nil) {
        self.inbox = inbox
        self.folder = folder
    }

    var isBusy: Bool { locked { active || waiting > 0 } }

    private func locked<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    // MARK: Requests

    func start() {
        guard let inbox else { return }
        // Whatever was running died with the previous process.
        inbox.write(VideoStatus(state: .idle))
        try? FileManager.default.removeItem(at: VideoDownloader.home.appendingPathComponent("work"))
        DistributedNotificationCenter.default().addObserver(
            forName: VideoInbox.notification, object: nil, queue: .main) { [weak self] _ in self?.serve() }
        serve()
    }

    private func serve() {
        for request in inbox?.take() ?? [] {
            switch request.action {
            case .cancel: cancel()
            case .reveal: reveal()
            case .download:
                guard let link = request.url.flatMap(VideoLink.init) else { continue }
                let media = (request.media ?? []).compactMap(URL.init(string:)).filter(VideoLink.isMediaURL)
                VideoNotifications.prepare()
                locked { waiting += 1 }
                queue.async { [weak self] in self?.perform(link, media: media) }
            }
        }
    }

    private func cancel() {
        locked {
            canceled = active
            fetch?.cancel()
            // Its working folder is thrown away, so nothing needs a graceful end; SIGTERM took 11 s.
            if child > 0 { kill(-child, SIGKILL) }
        }
    }

    private func reveal() {
        if let file = locked({ lastFile }), FileManager.default.fileExists(atPath: file.path) {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }

    private func perform(_ link: VideoLink, media: [URL]) {
        locked {
            waiting -= 1
            active = true
            canceled = false
        }
        defer { locked { active = false } }
        do {
            let files = try download(link, media: media)
            let name = files[0].lastPathComponent
            log("Video saved from \(link.site.rawValue): \(files.count) file(s).")
            set(.done, link, files.count > 1 ? "\(name) and \(files.count - 1) more" : name)
            VideoNotifications.show("Video saved to Downloads", name, file: files[0])
        } catch {
            let text = locked({ canceled }) ? "Canceled." : error.localizedDescription
            log("Video download from \(link.site.rawValue) failed: \(text)")
            set(.failed, link, text)
            if !locked({ canceled }) { VideoNotifications.show("Video was not downloaded", text, file: nil) }
        }
    }

    private func set(_ state: VideoStatus.State, _ link: VideoLink, _ message: String, _ progress: Double? = nil) {
        let next = VideoStatus(state: state, url: link.url.absoluteString, message: message,
                               progress: progress, waiting: locked { waiting })
        // Progress arrives many times a second; the popup looks twice a second.
        if next.state == status.state, next.message == status.message, Date().timeIntervalSince(lastWrite) < 0.3 { return }
        status = next
        lastWrite = Date()
        inbox?.write(next)
        onStatus?(next)
    }

    // MARK: Work

    /// Blocking. Returns the saved files.
    func download(_ link: VideoLink, media: [URL]) throws -> [URL] {
        set(.working, link, "Looking for the video…")
        let work = VideoDownloader.home.appendingPathComponent("work/\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        // Instagram answers the signed-in page itself, so that link is the best one.
        if link.site == .instagram, !media.isEmpty, let files = try? direct(media, link, work) { return files }
        try checkCanceled()
        do {
            if link.site == .threads {
                let videos = try threadsVideos(link)
                guard !videos.isEmpty else { throw VideoError("There is no video in this post.") }
                return try direct(videos, link, work)
            }
            return try viaYtDlp(link, work)
        } catch {
            // The public way failed: use what the page showed to the signed-in reader.
            try checkCanceled()
            guard link.site != .instagram, !media.isEmpty else { throw error }
            return try direct(media, link, work)
        }
    }

    private func checkCanceled() throws {
        if locked({ canceled }) { throw VideoError.canceled }
    }

    private func direct(_ urls: [URL], _ link: VideoLink, _ work: URL) throws -> [URL] {
        var files: [URL] = []
        for (i, url) in urls.enumerated() {
            let file = work.appendingPathComponent("direct-\(i).mp4")
            try fetchFile(url, to: file) { [weak self] in self?.set(.working, link, "Downloading…", $0) }
            guard isVideo(file) else { throw VideoError("The site sent something that is not a video.") }
            files.append(playable(file, link))
        }
        let author = link.site == .threads ? link.url.pathComponents.first { $0.hasPrefix("@") } : nil
        return try files.enumerated().map { i, file in
            try save(file, as: VideoFormats.fileName(link: link, title: nil, author: author.map { String($0.dropFirst()) },
                                                     part: files.count > 1 ? i + 1 : nil))
        }
    }

    private func playable(_ file: URL, _ link: VideoLink) -> URL {
        VideoJoiner.playable(file) { [weak self] in self?.set(.working, link, "Converting for QuickTime…") } ?? file
    }

    private func threadsVideos(_ link: VideoLink) throws -> [URL] {
        // Threads gives the full page only to what looks like a browser opening it.
        var request = URLRequest(url: link.url, timeoutInterval: 30)
        for (name, value) in [
            "User-Agent": "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/27.0 Safari/605.1.15",
            "Accept": "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            "Sec-Fetch-Dest": "document", "Sec-Fetch-Mode": "navigate", "Sec-Fetch-Site": "none",
        ] { request.setValue(value, forHTTPHeaderField: name) }
        let data = try fetchData(request)
        return VideoFormats.threadsVideos(html: String(decoding: data, as: UTF8.self), code: link.id ?? "")
    }

    private func viaYtDlp(_ link: VideoLink, _ work: URL) throws -> [URL] {
        let tools = VideoTools(fetchData: fetchData, fetchFile: { [weak self] url, file, name in
            try self?.fetchFile(url, to: file) { self?.set(.working, link, "Getting \(name) (first time only)…", $0) }
        })
        try tools.prepare(deno: link.site == .youtube)
        set(.working, link, "Looking for the video…")

        var info: [String: Any]
        do {
            info = try describe(link, tools, work)
        } catch {
            // Sites change often and yt-dlp follows within days: a failure is the
            // moment to look for a newer one.
            try checkCanceled()
            guard try tools.updateYtDlp() else { throw error }
            set(.working, link, "Looking for the video…")
            info = try describe(link, tools, work)
        }
        if info["is_live"] as? Bool == true { throw VideoError("This is a live stream. Try again after it ends.") }

        // A post with several videos is a playlist of them.
        let entries = (info["entries"] as? [[String: Any]]) ?? [info]
        var files: [(URL, String)] = []
        for (i, entry) in entries.prefix(20).enumerated() {
            guard let pick = VideoFormats.pick(entry) else { continue }
            let description = work.appendingPathComponent("info-\(i).json")
            try JSONSerialization.data(withJSONObject: entry).write(to: description)
            let video = work.appendingPathComponent("video-\(i).mp4")
            try get(pick.video, to: video, description, link, tools, work, "Downloading…")
            var result = video
            if let track = pick.audio {
                let audio = work.appendingPathComponent("audio-\(i).m4a")
                try get(track, to: audio, description, link, tools, work, "Downloading the sound…")
                set(.working, link, "Joining picture and sound…")
                result = work.appendingPathComponent("joined-\(i).mp4")
                try VideoJoiner.join(video: video, audio: audio, to: result)
            }
            let author = (entry["channel"] ?? entry["uploader"]) as? String
            result = playable(result, link)
            files.append((result, VideoFormats.fileName(link: link, title: entry["title"] as? String, author: author,
                                                        part: entries.count > 1 ? i + 1 : nil)))
        }
        guard !files.isEmpty else { throw VideoError("There is no video here that can be saved as a file.") }
        return try files.map { try save($0.0, as: $0.1) }
    }

    private func describe(_ link: VideoLink, _ tools: VideoTools, _ work: URL) throws -> [String: Any] {
        let output = work.appendingPathComponent("description.json")
        let (code, errors) = try ytDlp(["-J", "--no-playlist", "--", link.url.absoluteString], tools, work, output: output)
        try checkCanceled()
        guard code == 0, let info = try JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: Any]
        else { throw VideoError(VideoFormats.explain(errors)) }
        return info
    }

    private func get(_ format: String, to file: URL, _ description: URL, _ link: VideoLink,
                     _ tools: VideoTools, _ work: URL, _ message: String) throws {
        let (code, errors) = try ytDlp(
            ["--load-info-json", description.path, "-f", format, "--fixup", "never", "--newline", "--progress",
             "--progress-template", "download:TP %(progress.downloaded_bytes)s/%(progress.total_bytes,progress.total_bytes_estimate)s",
             "-o", file.path.replacingOccurrences(of: "%", with: "%%")], tools, work) { [weak self] line in
            if let done = VideoFormats.progress(line) { self?.set(.working, link, message, done) }
        }
        try checkCanceled()
        guard code == 0, FileManager.default.fileExists(atPath: file.path) else {
            throw VideoError(VideoFormats.explain(errors))
        }
    }

    private func ytDlp(_ args: [String], _ tools: VideoTools, _ work: URL, output: URL? = nil,
                       onLine: @escaping (String) -> Void = { _ in }) throws -> (Int32, String) {
        try IsolatedProcess.run(
            tools.ytDlp.path, ["--ignore-config", "--no-warnings", "--no-cache-dir", "--socket-timeout", "20"] + args,
            work: work, tools: tools.folder, output: output,
            started: { [weak self] pid in self?.locked { self?.child = pid } }, onLine: onLine)
    }

    /// Moves a finished file to Downloads (or the given folder) under a free name.
    private func save(_ file: URL, as name: String) throws -> URL {
        let fm = FileManager.default
        guard let downloads = folder ?? fm.urls(for: .downloadsDirectory, in: .userDomainMask).first else {
            throw VideoError("There is no Downloads folder.")
        }
        let target = downloads.appendingPathComponent(VideoFormats.freeName(name) {
            fm.fileExists(atPath: downloads.appendingPathComponent($0).path)
        })
        do { try fm.moveItem(at: file, to: target) } catch {
            throw VideoError("Could not save to \(downloads.lastPathComponent): \(error.localizedDescription)")
        }
        // The Dock's Downloads stack bounces, as after a Safari download.
        if folder == nil {
            DistributedNotificationCenter.default().post(
                name: Notification.Name("com.apple.DownloadFileFinished"), object: target.path)
        }
        locked { lastFile = target }
        return target
    }

    private func isVideo(_ file: URL) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: file), let head = try? handle.read(upToCount: 12) else { return false }
        return head.count == 12 && head[4..<8] == Data("ftyp".utf8)
    }

    // MARK: Network

    private func fetchData(_ request: URLRequest) throws -> Data {
        let done = DispatchSemaphore(value: 0)
        var result: Result<Data, Error> = .failure(VideoError("No answer."))
        let task = URLSession(configuration: .ephemeral).dataTask(with: request) { data, response, error in
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            if let error { result = .failure(error) }
            else if code == 200, let data { result = .success(data) }
            else { result = .failure(VideoError("\(request.url?.host ?? "The site") answered with error \(code).")) }
            done.signal()
        }
        try track(task)
        done.wait()
        locked { fetch = nil }
        return try result.get()
    }

    private func fetchFile(_ url: URL, to file: URL, progress: @escaping (Double?) -> Void) throws {
        let delegate = DownloadDelegate(file: file, progress: progress)
        let session = URLSession(configuration: .ephemeral, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try track(session.downloadTask(with: url))
        delegate.done.wait()
        locked { fetch = nil }
        try checkCanceled()
        if let problem = delegate.problem { throw problem }
    }

    private func track(_ task: URLSessionTask) throws {
        try checkCanceled()
        locked { fetch = task }
        task.resume()
    }
}

private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate {
    let file: URL
    let progress: (Double?) -> Void
    let done = DispatchSemaphore(value: 0)
    private(set) var problem: Error?

    init(file: URL, progress: @escaping (Double?) -> Void) {
        self.file = file
        self.progress = progress
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData bytesWritten: Int64,
                    totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        progress(totalBytesExpectedToWrite > 0 ? Double(totalBytesWritten) / Double(totalBytesExpectedToWrite) : nil)
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        let code = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            problem = VideoError("\(downloadTask.originalRequest?.url?.host ?? "The site") answered with error \(code).")
            return
        }
        do {
            try? FileManager.default.removeItem(at: file)
            try FileManager.default.moveItem(at: location, to: file)
        } catch { problem = error }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error { problem = error }
        done.signal()
    }
}

// MARK: - Tools

/// yt-dlp and deno in Application Support, fetched on demand.
struct VideoTools {
    let folder = VideoDownloader.home.appendingPathComponent("tools", isDirectory: true)
    let fetchData: (URLRequest) throws -> Data
    let fetchFile: (URL, URL, String) throws -> Void

    var ytDlp: URL { folder.appendingPathComponent("yt-dlp/yt-dlp_macos") }
    private var deno: URL { folder.appendingPathComponent("deno/deno") }
    private static let ytDlpRelease = "https://github.com/yt-dlp/yt-dlp/releases/latest/download/"
    private static let denoRelease = "https://github.com/denoland/deno/releases/latest/download/"
    static let checkEvery: TimeInterval = 7 * 24 * 3600

    func prepare(deno needsDeno: Bool) throws {
        let fm = FileManager.default
        if !fm.isExecutableFile(atPath: ytDlp.path) {
            try updateYtDlp()
        } else if age(of: ytDlp.deletingLastPathComponent()) > VideoTools.checkEvery {
            // A week-old copy still works: no reason to stop when GitHub is unreachable.
            _ = try? updateYtDlp()
        }
        if needsDeno, !fm.isExecutableFile(atPath: deno.path) {
            #if arch(arm64)
            let zip = "deno-aarch64-apple-darwin.zip"
            #else
            let zip = "deno-x86_64-apple-darwin.zip"
            #endif
            try install(zip, from: VideoTools.denoRelease, sums: zip + ".sha256sum", as: "deno", name: "deno")
        }
    }

    /// true when a different version was installed.
    @discardableResult
    func updateYtDlp() throws -> Bool {
        let zip = "yt-dlp_macos.zip"
        return try install(zip, from: VideoTools.ytDlpRelease, sums: "SHA2-256SUMS", as: "yt-dlp", name: "yt-dlp")
    }

    private func age(of folder: URL) -> TimeInterval {
        let date = (try? FileManager.default.attributesOfItem(atPath: folder.path))?[.modificationDate] as? Date
        return Date().timeIntervalSince(date ?? .distantPast)
    }

    @discardableResult
    private func install(_ zip: String, from release: String, sums: String, as folderName: String, name: String) throws -> Bool {
        let fm = FileManager.default
        let target = folder.appendingPathComponent(folderName, isDirectory: true)
        let mark = folder.appendingPathComponent(folderName + ".sha256")
        let list = String(decoding: try fetchData(URLRequest(url: URL(string: release + sums)!, timeoutInterval: 30)), as: UTF8.self)
        guard let expected = VideoFormats.checksum(of: zip, in: list) else {
            throw VideoError("The release of \(name) has no checksum.")
        }
        if fm.fileExists(atPath: target.path), (try? String(contentsOf: mark, encoding: .utf8)) == expected {
            try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)   // checked today
            return false
        }
        let fresh = folder.appendingPathComponent(folderName + ".new", isDirectory: true)
        try? fm.removeItem(at: fresh)
        try fm.createDirectory(at: fresh, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: fresh) }
        let archive = fresh.appendingPathComponent(zip)
        try fetchFile(URL(string: release + zip)!, archive, name)
        guard sha256(archive) == expected else { throw VideoError("The downloaded \(name) does not match its checksum.") }
        guard run("/usr/bin/ditto", ["-x", "-k", archive.path, fresh.path]) == 0 else {
            throw VideoError("Could not unpack \(name).")
        }
        try fm.removeItem(at: archive)
        try? fm.removeItem(at: target)
        try fm.moveItem(at: fresh, to: target)
        try? fm.setAttributes([.modificationDate: Date()], ofItemAtPath: target.path)
        try expected.write(to: mark, atomically: true, encoding: .utf8)
        log("Video tools: installed \(name).")
        return true
    }
}

// MARK: - Isolated process

/// Runs a program without this app's permissions (see the top of the file).
enum IsolatedProcess {
    static let profile = """
    (version 1)
    (allow default)
    (deny file-write*)
    (allow file-write* (subpath (param "WORK")) (literal "/dev/null") (literal "/dev/dtracehelper"))
    (deny file-read-data (subpath (param "HOME")) (subpath "/Volumes"))
    (allow file-read-data (subpath (param "WORK")) (subpath (param "TOOLS")))
    (deny appleevent-send)
    (deny mach-lookup (global-name "com.apple.pasteboard.1"))
    """

    /// No output for this long means it hangs.
    static let silence: TimeInterval = 120

    /// Blocking. `output`: a file for stdout; without it lines go to `onLine`.
    static func run(_ program: String, _ args: [String], work: URL, tools: URL, output: URL?,
                    started: (pid_t) -> Void, onLine: @escaping (String) -> Void) throws -> (Int32, String) {
        let command = ["/usr/bin/sandbox-exec", "-p", profile, "-D", "WORK=\(real(work))", "-D", "TOOLS=\(real(tools))",
                       "-D", "HOME=\(real(FileManager.default.homeDirectoryForCurrentUser))", program] + args
        let environment = ["HOME=\(work.path)", "TMPDIR=\(work.path)", "LC_ALL=en_US.UTF-8",
                           "PATH=\(tools.appendingPathComponent("deno").path):/usr/bin:/bin"]
        let errorFile = work.appendingPathComponent("errors.txt")
        var ends: [Int32] = [0, 0]
        guard pipe(&ends) == 0 else { throw VideoError("Could not start the downloader.") }

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
        if let output {
            posix_spawn_file_actions_addopen(&actions, 1, output.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        } else {
            posix_spawn_file_actions_adddup2(&actions, ends[1], 1)
        }
        posix_spawn_file_actions_addopen(&actions, 2, errorFile.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        posix_spawn_file_actions_addchdir_np(&actions, work.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        // Its own process group (canceling reaches deno too) and only the listed files open.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))
        posix_spawnattr_setpgroup(&attributes, 0)
        // Private but long-standing (browsers and terminals use it). Without it the child
        // would act with TouchPass's Accessibility grant, so its absence is an error.
        typealias Disclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim"),
              unsafeBitCast(symbol, to: Disclaim.self)(&attributes, 1) == 0 else {
            close(ends[0]); close(ends[1])
            throw VideoError("This macOS cannot start the downloader separately from TouchPass.")
        }

        var argv: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup($0) } + [nil]
        defer { (argv + envp).forEach { free($0) } }
        var pid: pid_t = 0
        let problem = posix_spawn(&pid, command[0], &actions, &attributes, &argv, &envp)
        close(ends[1])
        guard problem == 0 else {
            close(ends[0])
            throw VideoError("Could not start the downloader: \(String(cString: strerror(problem))).")
        }
        started(pid)
        defer { started(0) }

        let watchdog = DispatchSource.makeTimerSource(queue: .global())
        let hung = { _ = kill(-pid, SIGKILL) }
        watchdog.setEventHandler(handler: hung)
        watchdog.schedule(deadline: .now() + silence)
        watchdog.resume()

        var pending = Data()
        var chunk = [UInt8](repeating: 0, count: 65536)
        while output == nil {
            let count = read(ends[0], &chunk, chunk.count)
            if count <= 0 { break }
            watchdog.schedule(deadline: .now() + silence)
            pending.append(contentsOf: chunk[0..<count])
            while let end = pending.firstIndex(of: 10) {
                onLine(String(decoding: pending[pending.startIndex..<end], as: UTF8.self))
                pending = Data(pending[(end + 1)...])
            }
        }
        close(ends[0])
        var result: Int32 = 0
        while waitpid(pid, &result, 0) < 0, errno == EINTR {}
        watchdog.cancel()
        let errors = (try? String(contentsOf: errorFile, encoding: .utf8)) ?? ""
        return (result & 0x7f == 0 ? (result >> 8) & 0xff : -1, errors)
    }

    /// The sandbox compares real paths: /private/var, not /var.
    private static func real(_ url: URL) -> String {
        guard let path = realpath(url.path, nil) else { return url.path }
        defer { free(path) }
        return String(cString: path)
    }
}

// MARK: - Tracks

/// Joins and converts tracks with AVFoundation, so ffmpeg is not needed.
enum VideoJoiner {
    static func join(video: URL, audio: URL, to target: URL) throws {
        let done = DispatchSemaphore(value: 0)
        var problem: Error?
        Task.detached {
            do { try await compose(video, audio, target) } catch { problem = error }
            done.signal()
        }
        done.wait()
        if let problem { throw VideoError("Could not join picture and sound: \(problem.localizedDescription)") }
    }

    private static func compose(_ video: URL, _ audio: URL, _ target: URL) async throws {
        let whole = AVMutableComposition()
        for (file, type) in [(video, AVMediaType.video), (audio, .audio)] {
            let asset = AVURLAsset(url: file)
            guard let source = try await asset.loadTracks(withMediaType: type).first,
                  let track = whole.addMutableTrack(withMediaType: type, preferredTrackID: kCMPersistentTrackID_Invalid)
            else { throw VideoError("a track is missing") }
            let end = try realEnd(of: source, in: asset)
            try track.insertTimeRange(CMTimeRange(start: .zero, end: end), of: source, at: .zero)
            if type == .video { track.preferredTransform = try await source.load(.preferredTransform) }
        }
        try await write(whole, AVAssetExportPresetPassthrough, to: target)
    }

    /// YouTube's separate tracks are fragmented mp4 files, and AVFoundation reports twice
    /// their length: the header's duration plus the fragments'. The samples do not lie.
    private static func realEnd(of track: AVAssetTrack, in asset: AVAsset) throws -> CMTime {
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? VideoError("a track is unreadable") }
        var end = CMTime.zero
        while let sample = output.copyNextSampleBuffer() {
            // An empty buffer marks the (wrong) end of the track.
            guard CMSampleBufferGetNumSamples(sample) > 0 else { continue }
            let last = CMSampleBufferGetPresentationTimeStamp(sample) + CMSampleBufferGetDuration(sample)
            if last.isNumeric { end = max(end, last) }
        }
        guard reader.status == .completed, end > .zero else { throw reader.error ?? VideoError("a track is empty") }
        return end
    }

    /// QuickTime and iPhones do not open VP9 and older ones AV1 (Facebook sends both):
    /// such a file is converted to H.264 next to the original. nil: nothing to convert.
    static func playable(_ file: URL, converting: @escaping () -> Void) -> URL? {
        let done = DispatchSemaphore(value: 0)
        var result: URL?
        Task.detached {
            defer { done.signal() }
            do {
                VTRegisterSupplementalVideoDecoderIfAvailable(kCMVideoCodecType_VP9)
                let asset = AVURLAsset(url: file)
                guard let track = try await asset.loadTracks(withMediaType: .video).first,
                      let format = try await track.load(.formatDescriptions).first else { return }
                let codec = CMFormatDescriptionGetMediaSubType(format)
                guard codec == kCMVideoCodecType_VP9 || codec == kCMVideoCodecType_AV1 else { return }
                converting()
                let target = file.deletingPathExtension().appendingPathExtension("h264.mp4")
                try await write(asset, AVAssetExportPresetHighestQuality, to: target)
                result = target
            } catch {
                log("Video conversion failed, keeping the original: \(error.localizedDescription)")
            }
        }
        done.wait()
        return result
    }

    private static func write(_ asset: AVAsset, _ preset: String, to target: URL) async throws {
        guard let export = AVAssetExportSession(asset: asset, presetName: preset) else {
            throw VideoError("macOS cannot write this format")
        }
        export.outputURL = target
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        await export.export()
        guard export.status == .completed else { throw export.error ?? VideoError("unknown reason") }
    }
}

// MARK: - Notifications

/// The popup closes at the first click elsewhere, so the result is also a notification.
final class VideoNotifications: NSObject, UNUserNotificationCenterDelegate {
    private static let shared = VideoNotifications()

    /// Asked at the first download, when the reason is obvious.
    static func prepare() {
        let center = UNUserNotificationCenter.current()
        center.delegate = shared
        center.requestAuthorization(options: [.alert]) { _, _ in }
    }

    static func show(_ title: String, _ text: String, file: URL?) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = text
        if let file { content.userInfo = ["file": file.path] }
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        done([.banner, .list])
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                withCompletionHandler done: @escaping () -> Void) {
        if let path = response.notification.request.content.userInfo["file"] as? String {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
        }
        done()
    }
}

// MARK: - Command line

import CryptoKit

private func sha256(_ file: URL) -> String? {
    guard let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

/// `touchpass --download <link> [--to <folder>]`: the same path without the popup and the running app.
func runDownloadCommand(_ text: String, folder: String?) -> Bool {
    setvbuf(stdout, nil, _IOLBF, 0)   // progress is read through a pipe too
    guard let link = VideoLink(text) else {
        print("Not a link to a YouTube, Instagram, Threads or Facebook video.")
        return false
    }
    let downloader = VideoDownloader(inbox: nil, folder: folder.map { URL(fileURLWithPath: $0, isDirectory: true) })
    var last = ""
    downloader.onStatus = { status in
        let line = status.message + (status.progress.map { " \(Int($0 * 10) * 10)%" } ?? "")
        if line != last { print(line) }
        last = line
    }
    do {
        try downloader.download(link, media: []).forEach { print("Saved: \($0.path)") }
        return true
    } catch {
        print("Failed: \(error.localizedDescription)")
        return false
    }
}
