// How the sandboxed Safari extension and the app talk: small JSON files in their
// shared app group folder, plus a distributed notification that says "look there".
// Compiled into both.

import Foundation

public struct VideoRequest: Codable, Equatable {
    public enum Action: String, Codable { case download, cancel, reveal }
    public var action: Action
    public var url: String?
    /// Direct links the page itself gave to the signed-in reader.
    public var media: [String]?
    public var date: Date

    public init(action: Action, url: String? = nil, media: [String]? = nil, date: Date = Date()) {
        self.action = action
        self.url = url
        self.media = media
        self.date = date
    }
}

public struct VideoStatus: Codable, Equatable {
    public enum State: String, Codable { case idle, working, done, failed }
    public var state: State
    public var url: String?
    public var message: String
    /// 0…1 while the size is known.
    public var progress: Double?
    public var waiting: Int
    public var date: Date

    public init(state: State, url: String? = nil, message: String = "", progress: Double? = nil,
                waiting: Int = 0, date: Date = Date()) {
        self.state = state
        self.url = url
        self.message = message
        self.progress = progress
        self.waiting = waiting
        self.date = date
    }
}

public struct VideoInbox {
    /// Starts with the team ID: macOS then needs no provisioning profile for it.
    public static let group = "K8ZZA5DA72.com.arsidian.touchpass"
    public static let notification = Notification.Name("com.arsidian.touchpass.video")
    /// An older request was left while the app was off: nobody waits for it anymore.
    public static let maxAge: TimeInterval = 120

    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    /// nil in an ad-hoc build, which has no app group.
    public static func shared() -> VideoInbox? {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group).map { VideoInbox(folder: $0) }
    }

    private var requests: URL { folder.appendingPathComponent("requests", isDirectory: true) }
    private var statusFile: URL { folder.appendingPathComponent("status.json") }

    public func send(_ request: VideoRequest) throws {
        try FileManager.default.createDirectory(at: requests, withIntermediateDirectories: true)
        try JSONEncoder().encode(request).write(
            to: requests.appendingPathComponent(UUID().uuidString + ".json"), options: .atomic)
    }

    /// Removes and returns what is waiting, oldest first, without stale requests.
    public func take(now: Date = Date()) -> [VideoRequest] {
        let files = (try? FileManager.default.contentsOfDirectory(at: requests, includingPropertiesForKeys: nil)) ?? []
        return files.filter { $0.pathExtension == "json" }.compactMap { file -> VideoRequest? in
            defer { try? FileManager.default.removeItem(at: file) }
            return (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(VideoRequest.self, from: $0) }
        }
        .filter { abs(now.timeIntervalSince($0.date)) <= VideoInbox.maxAge }
        .sorted { $0.date < $1.date }
    }

    public func write(_ status: VideoStatus) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? JSONEncoder().encode(status).write(to: statusFile, options: .atomic)
    }

    public func status() -> VideoStatus {
        (try? Data(contentsOf: statusFile)).flatMap { try? JSONDecoder().decode(VideoStatus.self, from: $0) }
            ?? VideoStatus(state: .idle)
    }
}
