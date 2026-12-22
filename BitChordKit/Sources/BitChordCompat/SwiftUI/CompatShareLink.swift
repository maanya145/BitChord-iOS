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
        let controller = UIActivityViewController(activityItems: items, applicationActivities: nil)
        if let subject { controller.setValue(subject, forKey: "subject") }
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
