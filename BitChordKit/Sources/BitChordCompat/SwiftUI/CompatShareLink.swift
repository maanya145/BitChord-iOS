#if canImport(UIKit)
import SwiftUI
import UIKit

/// A stand-in for `ShareLink` (iOS 16): a button that opens the system share sheet.
///
/// Items are what `UIActivityViewController` takes: URLs, strings, images. The share sheet is
/// presented from the topmost view controller, so it works from inside SwiftUI sheets too.
public struct CompatShareLink<Label: View>: View {
    private let items: [Any]
    private let subject: String?
    private let label: Label

    public init(items: [Any], subject: String? = nil, @ViewBuilder label: () -> Label) {
        self.items = items
        self.subject = subject
        self.label = label()
    }

    public init(item: URL, subject: String? = nil, @ViewBuilder label: () -> Label) {
        self.init(items: [item], subject: subject, label: label)
    }

    public init(item: String, subject: String? = nil, @ViewBuilder label: () -> Label) {
        self.init(items: [item], subject: subject, label: label)
    }

    public init(item: UIImage, subject: String? = nil, @ViewBuilder label: () -> Label) {
        self.init(items: [item], subject: subject, label: label)
    }

    public var body: some View {
        Button {
            ShareSheet.present(items: items, subject: subject)
        } label: {
            label
        }
    }
}

public enum ShareSheet {
    /// Presents the system share sheet over whatever is on top.
    @MainActor
    public static func present(items: [Any], subject: String? = nil) {
        guard let top = topViewController() else { return }
        // UIActivityViewController has no public property for a subject line (Mail, Messages, …):
        // the documented way to supply one is a UIActivityItemSource implementing
        // `activityViewController(_:subjectForActivityType:)`, not `setValue(_:forKey:)` — KVC on a
        // key the class doesn't declare throws an uncaught NSUnknownKeyException, which crashes the
        // app outright if a future or past OS doesn't happen to expose that private, undocumented key.
        let activityItems = subject.map { [SubjectItemSource(subject: $0)] + items } ?? items
        let controller = UIActivityViewController(activityItems: activityItems, applicationActivities: nil)
        // iPad shows it as a popover, which needs somewhere to point.
        if let popover = controller.popoverPresentationController {
            popover.sourceView = top.view
            popover.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 0, height: 0)
            popover.permittedArrowDirections = []
        }
        top.present(controller, animated: true)
    }

    @MainActor
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first(where: { $0.activationState == .foregroundActive }) ?? scenes.first
        var top = scene?.windows.first(where: \.isKeyWindow)?.rootViewController ?? scene?.windows.first?.rootViewController
        while let presented = top?.presentedViewController { top = presented }
        return top
    }
}

/// Contributes only a subject line (read by Mail, Messages and a few other activities) through the
/// documented `UIActivityItemSource` API. It never contributes the subject as a shared item itself
/// (`itemForActivityType` always returns nil), so it adds nothing visible beyond the real `items`.
private final class SubjectItemSource: NSObject, UIActivityItemSource {
    private let subject: String

    init(subject: String) {
        self.subject = subject
    }

    func activityViewControllerPlaceholderItem(_ activityViewController: UIActivityViewController) -> Any {
        subject
    }

    func activityViewController(_ activityViewController: UIActivityViewController, itemForActivityType activityType: UIActivity.ActivityType?) -> Any? {
        nil
    }

    func activityViewController(_ activityViewController: UIActivityViewController, subjectForActivityType activityType: UIActivity.ActivityType?) -> String {
        subject
    }
}
#endif
