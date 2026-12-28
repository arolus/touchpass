// Which pages the Safari popup can download a video from. Compiled into both the
// app and the Safari extension, so the button and the downloader always agree.

import Foundation

public enum VideoSite: String, Codable {
    case youtube = "YouTube", instagram = "Instagram", threads = "Threads", facebook = "Facebook"
}

/// A link to one particular post or video, never a feed or a profile.
public struct VideoLink: Equatable {
    public let site: VideoSite
    /// The post's or video's own code; nil for Facebook links that hide it.
    public let id: String?
    /// Rebuilt without tracking parameters and playlists.
    public let url: URL

    public init?(_ text: String) {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(parts.scheme?.lowercased() ?? ""),
              parts.user == nil, parts.password == nil, parts.port == nil,
              var host = parts.host?.lowercased() else { return nil }
        for prefix in ["www.", "m.", "music.", "web."] where host.hasPrefix(prefix) {
            host.removeFirst(prefix.count)
            break
        }
        let path = parts.path.split(separator: "/").map(String.init)
        func query(_ name: String) -> String? { parts.queryItems?.first { $0.name == name }?.value }
        func made(_ site: VideoSite, _ id: String?, _ url: String) -> (VideoSite, String?, URL)? {
            URL(string: url).map { (site, id, $0) }
        }

        let found: (VideoSite, String?, URL)?
        switch host {
        case "youtube.com", "youtu.be":
            var id: String?
            if host == "youtu.be" {
                id = path.first
            } else if path == ["watch"] {
                id = query("v")
            } else if path.count >= 2, ["shorts", "live", "embed"].contains(path[0]) {
                id = path[1]
            }
            guard let id, isCode(id) else { return nil }
            found = made(.youtube, id, "https://www.youtube.com/watch?v=\(id)")
        case "instagram.com":
            guard let i = path.prefix(2).firstIndex(where: { ["p", "reel", "reels", "tv"].contains($0) }),
                  i + 1 < path.count, isCode(path[i + 1]) else { return nil }
            found = made(.instagram, path[i + 1], "https://www.instagram.com/\(path[i] == "p" ? "p" : "reel")/\(path[i + 1])/")
        case "threads.com", "threads.net":
            if path.count >= 3, path[0].hasPrefix("@"), path[1] == "post", isCode(path[2]) {
                found = made(.threads, path[2], "https://www.threads.com/\(path[0])/post/\(path[2])")
            } else if path.count >= 2, path[0] == "t", isCode(path[1]) {
                found = made(.threads, path[1], "https://www.threads.com/t/\(path[1])")
            } else {
                return nil
            }
        case "facebook.com", "fb.watch":
            var id: String?
            var known = false
            if host == "fb.watch" {
                known = !path.isEmpty
            } else if path.first == "watch" {
                id = query("v")
            } else if path.count >= 2, path[0] == "reel" {
                id = path[1]
            } else if path.count >= 3, path[1] == "videos" {
                id = path.last
            } else if path.count >= 3, path[0] == "share", ["r", "v", "p"].contains(path[1]) {
                known = true
            } else if path.count >= 3, path[1] == "posts" {
                known = true
            } else if ["story.php", "permalink.php"].contains(path.first ?? "") {
                known = query("story_fbid") != nil
            }
            if let value = id {
                guard value.allSatisfy({ $0.isASCII && $0.isNumber }) else { return nil }
                known = true
            }
            guard known else { return nil }
            var clean = URLComponents()
            clean.scheme = "https"
            clean.host = host == "fb.watch" ? host : "www.facebook.com"
            clean.path = parts.path
            let kept = (parts.queryItems ?? []).filter { ["v", "story_fbid", "id"].contains($0.name) }
            if !kept.isEmpty { clean.queryItems = kept }
            found = clean.url.map { (.facebook, id, $0) }
        default:
            return nil
        }
        guard let found else { return nil }
        (site, id, url) = found
    }

    /// Direct links to a file are taken only from Meta's own media servers.
    public static func isMediaURL(_ url: URL) -> Bool {
        guard url.scheme == "https", url.user == nil, url.port == nil, let host = url.host?.lowercased() else { return false }
        return host.hasSuffix(".fbcdn.net") || host.hasSuffix(".cdninstagram.com")
    }
}

private func isCode(_ text: String) -> Bool {
    (5...64).contains(text.count) && text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
}
