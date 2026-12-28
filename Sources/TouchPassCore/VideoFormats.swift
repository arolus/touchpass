// Decisions of the video downloader that need no network: what to take from
// yt-dlp's description of a video, from a Threads page, and how to name the file.

import Foundation

/// One video of a post, as links or yt-dlp format ids.
public struct VideoPick: Equatable {
    public let video: String
    /// A separate sound track to join, when the site keeps them apart.
    public let audio: String?
    public init(video: String, audio: String?) {
        self.video = video
        self.audio = audio
    }
}

public enum VideoFormats {
    /// Chooses formats from yt-dlp's `-J` output. There is no ffmpeg here: tracks are
    /// joined by AVFoundation, so only plain https mp4/m4a files qualify, H.264 first
    /// because every Apple device plays it.
    public static func pick(_ info: [String: Any]) -> VideoPick? {
        let formats = (info["formats"] as? [[String: Any]] ?? []).filter {
            $0["format_id"] is String && ["https", "http"].contains($0["protocol"] as? String ?? "")
                && !($0["has_drm"] as? Bool ?? false)
        }
        func text(_ f: [String: Any], _ key: String) -> String? { f[key] as? String }
        func number(_ f: [String: Any], _ key: String) -> Double { (f[key] as? NSNumber)?.doubleValue ?? -1 }
        func better(_ keys: [String]) -> ([String: Any], [String: Any]) -> Bool {
            { a, b in
                for key in keys where number(a, key) != number(b, key) { return number(a, key) < number(b, key) }
                return false
            }
        }
        func best(_ list: [[String: Any]], _ keys: [String]) -> [String: Any]? {
            // max(by:) returns the last of equals; the first one is the site's own preference.
            list.reversed().max(by: better(keys))
        }

        let mp4 = formats.filter { text($0, "ext") == "mp4" && text($0, "vcodec") != "none" }
        // An unknown codec means the site did not say: such files carry both tracks.
        let whole = best(mp4.filter { text($0, "acodec") != "none" }, ["quality", "height", "tbr"])
        let silent = mp4.filter { text($0, "acodec") == "none" }
        let h264 = silent.filter { text($0, "vcodec")?.hasPrefix("avc1") ?? false }
        let picture = best(h264.isEmpty ? silent : h264, ["height", "fps", "tbr"])
        let sound = best(formats.filter { text($0, "ext") == "m4a" && text($0, "vcodec") == "none" },
                         ["language_preference", "quality", "tbr"])

        if let picture, let sound {
            let wholeHeight = whole.map { number($0, "height") }
            // A whole file of unknown height is the site's main file (Facebook "hd").
            if wholeHeight == nil || (wholeHeight! > 0 && number(picture, "height") > wholeHeight!) {
                return VideoPick(video: text(picture, "format_id")!, audio: text(sound, "format_id"))
            }
        }
        if let whole { return VideoPick(video: text(whole, "format_id")!, audio: nil) }
        // No sound anywhere: a silent video.
        return picture.map { VideoPick(video: text($0, "format_id")!, audio: nil) }
    }

    /// Links to the videos of the post `code` in a Threads page. The page also carries
    /// related posts and replies with videos of their own, so the code must match.
    public static func threadsVideos(html: String, code: String) -> [URL] {
        var rest = html[...]
        while let open = rest.range(of: "<script type=\"application/json\"") {
            rest = rest[open.upperBound...]
            guard let start = rest.range(of: ">"), let end = rest.range(of: "</script>") else { break }
            defer { rest = rest[end.upperBound...] }
            guard start.upperBound <= end.lowerBound else { continue }
            let json = rest[start.upperBound..<end.lowerBound]
            guard json.contains("\"video_versions\""), json.contains("\"\(code)\""),
                  let root = try? JSONSerialization.jsonObject(with: Data(json.utf8)) else { continue }
            let found = videos(ofPost: code, in: root)
            if !found.isEmpty { return found }
        }
        return []
    }

    private static func videos(ofPost code: String, in node: Any) -> [URL] {
        if let list = node as? [Any] {
            for item in list {
                let found = videos(ofPost: code, in: item)
                if !found.isEmpty { return found }
            }
        } else if let dict = node as? [String: Any] {
            if dict["code"] as? String == code {
                let parts = [dict] + (dict["carousel_media"] as? [[String: Any]] ?? [])
                let found = parts.compactMap { part in
                    ((part["video_versions"] as? [[String: Any]])?.first?["url"] as? String).flatMap(URL.init(string:))
                }.filter(VideoLink.isMediaURL)
                if !found.isEmpty { return found }
            }
            for value in dict.values {
                let found = videos(ofPost: code, in: value)
                if !found.isEmpty { return found }
            }
        }
        return []
    }

    /// "Title.mp4" for YouTube; the other sites have no real titles, so
    /// "Instagram nba DheuGyCDgJu.mp4".
    public static func fileName(link: VideoLink, title: String?, author: String?, part: Int? = nil) -> String {
        var name = ""
        if link.site == .youtube { name = title ?? "" }
        if name.isEmpty { name = [link.site.rawValue, author, link.id].compactMap { $0 }.joined(separator: " ") }
        let banned = CharacterSet(charactersIn: "/:\\").union(.controlCharacters).union(.newlines)
        name = name.components(separatedBy: banned).joined(separator: " ")
            .split(separator: " ").joined(separator: " ")
        while name.hasPrefix(".") { name.removeFirst() }
        // 255 bytes is the file system's limit; Cyrillic takes two per letter.
        while name.utf8.count > 180 { name.removeLast() }
        name = name.trimmingCharacters(in: .whitespaces)
        if name.isEmpty { name = "Video" }
        return name + (part.map { " (\($0))" } ?? "") + ".mp4"
    }

    /// The first free name: "a.mp4", "a 2.mp4", …
    public static func freeName(_ name: String, taken: (String) -> Bool) -> String {
        guard taken(name) else { return name }
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        return (2...).lazy.map { "\(base) \($0).\(ext)" }.first { !taken($0) }!
    }

    /// The checksum of `file` in a `sha256sum`-style list.
    public static func checksum(of file: String, in list: String) -> String? {
        for line in list.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            guard words.count == 2, words[1].drop(while: { $0 == "*" }) == file, words[0].count == 64 else { continue }
            return words[0].lowercased()
        }
        return nil
    }

    /// Progress lines printed with `--progress-template "TP %(downloaded)s/%(total)s"`.
    public static func progress(_ line: String) -> Double? {
        guard line.hasPrefix("TP ") else { return nil }
        let numbers = line.dropFirst(3).split(separator: "/").map { Double($0) }
        guard numbers.count == 2, let done = numbers[0], let total = numbers[1], total > 0 else { return nil }
        return min(done / total, 1)
    }

    /// yt-dlp's last error in words fit for a small popup.
    public static func explain(_ errors: String) -> String {
        let line = errors.split(whereSeparator: \.isNewline).last { $0.hasPrefix("ERROR:") }.map(String.init) ?? ""
        let low = line.lowercased()
        if low.contains("log in") || low.contains("login") || low.contains("logged-in") || low.contains("cookies")
            || low.contains("sign in") || low.contains("private") {
            return "The site shows this video only to signed-in people."
        }
        if low.contains("no video") || low.contains("unsupported url") { return "There is no video in this post." }
        if line.isEmpty { return "The download failed." }
        var text = line.replacingOccurrences(of: "ERROR: ", with: "")
        if text.hasPrefix("["), let end = text.range(of: ": ") { text = String(text[end.upperBound...]) }
        return text.count > 200 ? String(text.prefix(200)) + "…" : text
    }
}
