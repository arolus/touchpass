// The extension's native side. It lives in Safari's sandbox and only passes the popup's
// requests to the app through the shared folder (VideoInbox.swift) and the app's status
// back. Built together with VideoLink.swift and VideoInbox.swift from TouchPassCore.

import AppKit
import SafariServices

@objc(SafariWebExtensionHandler)
final class SafariWebExtensionHandler: NSObject, NSExtensionRequestHandling {
    func beginRequest(with context: NSExtensionContext) {
        let item = context.inputItems.first as? NSExtensionItem
        let message = item?.userInfo?[SFExtensionMessageKey] as? [String: Any] ?? [:]
        let response = NSExtensionItem()
        response.userInfo = [SFExtensionMessageKey: answer(message)]
        context.completeRequest(returningItems: [response])
    }

    func answer(_ message: [String: Any]) -> [String: Any] {
        guard let inbox = VideoInbox.shared() else {
            return ["error": "This build of TouchPass is not signed, so it cannot download videos."]
        }
        let link = (message["url"] as? String).flatMap(VideoLink.init)
        do {
            switch message["command"] as? String {
            case "download":
                guard let link else { return ["error": "This page is not a video."] }
                let media = (message["media"] as? [String] ?? []).prefix(20)
                try send(VideoRequest(action: .download, url: link.url.absoluteString, media: Array(media)), inbox)
            case "cancel": try send(VideoRequest(action: .cancel), inbox)
            case "reveal": try send(VideoRequest(action: .reveal), inbox)
            default: break
            }
        } catch {
            return ["error": "TouchPass did not get the request: \(error.localizedDescription)"]
        }

        let status = inbox.status()
        var result: [String: Any] = [
            "state": status.state.rawValue, "message": status.message, "waiting": status.waiting,
            "date": status.date.timeIntervalSince1970 * 1000,
            "current": link != nil && status.url == link?.url.absoluteString,
        ]
        if let progress = status.progress { result["progress"] = progress }
        if let link { result["site"] = link.site.rawValue }
        if let id = link?.id { result["id"] = id }
        return result
    }

    private func send(_ request: VideoRequest, _ inbox: VideoInbox) throws {
        try inbox.send(request)
        DistributedNotificationCenter.default().postNotificationName(
            VideoInbox.notification, object: nil, userInfo: nil, deliverImmediately: true)
        // The app reads what is waiting when it starts.
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.arsidian.touchpass").isEmpty else { return }
        // …/TouchPass.app/Contents/PlugIns/TouchPassSafari.appex
        let app = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let options = NSWorkspace.OpenConfiguration()
        options.activates = false
        NSWorkspace.shared.openApplication(at: app, configuration: options)
    }
}
