import EYZFlowPushCore
import Foundation
import UserNotifications

/// The Notification Service Extension for EYZFlow campaigns: downloads the
/// campaign image (`fcm_options.image`) and attaches it, so the notification
/// shows it large. Without an image, or when the download fails or takes too
/// long, the notification shows as sent.
///
/// In your extension target, make the principal class a subclass:
///
/// ```swift
/// import EYZFlowPushNotificationService
///
/// final class NotificationService: EYZFlowPushNotificationService {}
/// ```
///
/// It uses no Firebase and nothing an extension may not use.
open class EYZFlowPushNotificationService: UNNotificationServiceExtension {
    /// How long the image download may take. iOS gives the extension about
    /// 30 seconds in all.
    open var imageTimeout: TimeInterval { 20 }

    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var original: UNNotificationContent?

    override open func didReceive(
        _ request: UNNotificationRequest,
        withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void
    ) {
        lock.lock()
        self.contentHandler = contentHandler
        original = request.content
        lock.unlock()

        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            deliver(request.content)
            return
        }
        let timeout = imageTimeout
        Task {
            let result = await Self.attachImage(to: content, timeout: timeout)
            deliver(result)
        }
    }

    override open func serviceExtensionTimeWillExpire() {
        lock.lock()
        let fallback = original
        lock.unlock()
        if let fallback { deliver(fallback) }
    }

    /// Calls the content handler once; later calls do nothing.
    private func deliver(_ content: UNNotificationContent) {
        lock.lock()
        let handler = contentHandler
        contentHandler = nil
        lock.unlock()
        handler?(content)
    }

    /// `content` with its image attached, when the payload has an https image
    /// and it downloads within `timeout`; else `content` unchanged. For an
    /// extension with its own service class.
    public static func attachImage(
        to content: UNMutableNotificationContent,
        timeout: TimeInterval = 20
    ) async -> UNNotificationContent {
        guard let imageURL = EYZFlowPushMessage.imageURL(in: content.userInfo),
              let attachment = await downloadAttachment(imageURL, timeout: timeout)
        else { return content }
        content.attachments = [attachment]
        return content
    }

    /// The image at `url` as a notification attachment, or nil.
    public static func downloadAttachment(_ url: URL, timeout: TimeInterval) async -> UNNotificationAttachment? {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (downloaded, response) = try await session.download(from: url)
            if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: downloaded)
                return nil
            }
            let fileExtension = notificationImageFileExtension(mimeType: response.mimeType, url: url)
            let folder = FileManager.default.temporaryDirectory
                .appendingPathComponent("eyzflow-push-\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("image.\(fileExtension)")
            try FileManager.default.moveItem(at: downloaded, to: file)
            // iOS moves the file into its own store when the attachment is made.
            return try UNNotificationAttachment(identifier: "image", url: file, options: nil)
        } catch {
            return nil
        }
    }
}
