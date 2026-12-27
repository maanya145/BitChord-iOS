#if canImport(UIKit)
import QuartzCore
import SwiftUI
import UIKit

// SwiftUI modifiers that arrived after iOS 15, as `compat…` methods.
//
// They are named apart from the system ones on purpose: a method with the same signature in
// another module would make every call ambiguous. Where the system has the feature, each one
// calls it, so iOS 16/17+ devices behave as before; on iOS 15 it falls back to UIKit or does
// nothing (the comment on each says which).

// MARK: - Sheets (UISheetPresentationController exists from iOS 15)

/// A sheet height. iOS 15's sheet has only medium and large, so `fraction` and `height`
/// become medium there; iOS 16+ honours them.
public enum CompatDetent: Hashable {
    case medium
    case large
    case fraction(CGFloat)
    case height(CGFloat)

    @available(iOS 16.0, *)
    fileprivate var native: PresentationDetent {
        switch self {
        case .medium: return .medium
        case .large: return .large
        case .fraction(let fraction): return .fraction(fraction)
        case .height(let height): return .height(height)
        }
    }

    fileprivate var isLarge: Bool {
        if case .large = self { return true }
        return false
    }
}

/// Finds the sheet (or any modal) this view is shown in and lets `configure` adjust it.
private struct PresentationProbe: UIViewControllerRepresentable {
    let configure: (_ presented: UIViewController, _ sheet: UISheetPresentationController?) -> Void

    func makeUIViewController(context: Context) -> Probe {
        Probe(configure: configure)
    }

    func updateUIViewController(_ controller: Probe, context: Context) {
        controller.configure = configure
        controller.apply()
    }

    final class Probe: UIViewController {
        var configure: (UIViewController, UISheetPresentationController?) -> Void

        init(configure: @escaping (UIViewController, UISheetPresentationController?) -> Void) {
            self.configure = configure
            super.init(nibName: nil, bundle: nil)
            view.isUserInteractionEnabled = false
            view.backgroundColor = .clear
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            apply()
        }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            apply()
        }

        func apply() {
            // `presentationController` is the nearest ancestor's, so a child controller finds the
            // sheet (or full-screen cover) its page is shown in; nil when it is not in one.
            guard let presentation = presentationController else { return }
            configure(presentation.presentedViewController, presentation as? UISheetPresentationController)
        }
    }
}

public extension View {
    /// `presentationDetents` (iOS 16). On iOS 15: medium and/or large.
    @ViewBuilder
    func compatPresentationDetents(_ detents: [CompatDetent]) -> some View {
        if #available(iOS 16.0, *) {
            presentationDetents(Set(detents.map(\.native)))
        } else {
            background(PresentationProbe { _, sheet in
                guard let sheet else { return }
                var resolved: [UISheetPresentationController.Detent] = []
                if detents.contains(where: { !$0.isLarge }) { resolved.append(.medium()) }
                if detents.contains(where: \.isLarge) || resolved.isEmpty { resolved.append(.large()) }
                if sheet.detents != resolved { sheet.detents = resolved }
            })
        }
    }

    /// `presentationDragIndicator(.visible)` (iOS 16).
    @ViewBuilder
    func compatPresentationDragIndicatorVisible() -> some View {
        if #available(iOS 16.0, *) {
            presentationDragIndicator(.visible)
        } else {
            background(PresentationProbe { _, sheet in sheet?.prefersGrabberVisible = true })
        }
    }

    /// `presentationCornerRadius` (iOS 16.4).
    @ViewBuilder
    func compatPresentationCornerRadius(_ radius: CGFloat) -> some View {
        if #available(iOS 16.4, *) {
            presentationCornerRadius(radius)
        } else {
            background(PresentationProbe { _, sheet in sheet?.preferredCornerRadius = radius })
        }
    }

    /// `presentationBackground(_:)` (iOS 16.4). Before that the sheet's own background is cleared and
    /// `style` is drawn behind the content instead.
    @ViewBuilder
    func compatPresentationBackground<S: ShapeStyle>(_ style: S) -> some View {
        if #available(iOS 16.4, *) {
            presentationBackground(style)
        } else {
            background(Rectangle().fill(style).ignoresSafeArea())
                .background(PresentationProbe { presented, _ in presented.view.backgroundColor = .clear })
        }
    }

    /// `presentationBackground { … }` (iOS 16.4).
    @ViewBuilder
    func compatPresentationBackground<V: View>(@ViewBuilder _ content: () -> V) -> some View {
        if #available(iOS 16.4, *) {
            presentationBackground(content: content)
        } else {
            let background = content()
            self.background(background.ignoresSafeArea())
                .background(PresentationProbe { presented, _ in presented.view.backgroundColor = .clear })
        }
    }
}

// MARK: - Scrolling

public enum CompatKeyboardDismissMode {
    case immediately
    case interactively
}

public extension View {
    /// `scrollBounceBehavior(.basedOnSize)` (iOS 16.4); no effect before.
    @ViewBuilder
    func compatScrollBounceBasedOnSize() -> some View {
        if #available(iOS 16.4, *) {
            scrollBounceBehavior(.basedOnSize)
        } else {
            self
        }
    }

    /// `scrollClipDisabled()` (iOS 17); scroll views keep clipping before.
    @ViewBuilder
    func compatScrollClipDisabled() -> some View {
        if #available(iOS 17.0, *) {
            scrollClipDisabled()
        } else {
            self
        }
    }

    /// `scrollDismissesKeyboard` (iOS 16); keyboards stay up while scrolling before.
    @ViewBuilder
    func compatScrollDismissesKeyboard(_ mode: CompatKeyboardDismissMode) -> some View {
        if #available(iOS 16.0, *) {
            scrollDismissesKeyboard(mode == .immediately ? .immediately : .interactively)
        } else {
            self
        }
    }

    /// `scrollContentBackground(.hidden)` (iOS 16). On iOS 15 a `List` is a table view; the one
    /// next to this view's background is found and made transparent.
    @ViewBuilder
    func compatHidesScrollContentBackground() -> some View {
        if #available(iOS 16.0, *) {
            scrollContentBackground(.hidden)
        } else {
            background(TableBackgroundClearer())
        }
    }

    /// `scrollDisabled(_:)` (iOS 16). On iOS 15 touches are blocked while disabled, which also
    /// stops scrolling.
    @ViewBuilder
    func compatScrollDisabled(_ disabled: Bool) -> some View {
        if #available(iOS 16.0, *) {
            scrollDisabled(disabled)
        } else {
            allowsHitTesting(!disabled)
        }
    }

    /// `scrollTargetLayout()` (iOS 17); no snapping before.
    @ViewBuilder
    func compatScrollTargetLayout() -> some View {
        if #available(iOS 17.0, *) {
            scrollTargetLayout()
        } else {
            self
        }
    }

    /// `scrollTargetBehavior(.viewAligned)` (iOS 17); no snapping before.
    @ViewBuilder
    func compatScrollTargetsViewAligned() -> some View {
        if #available(iOS 17.0, *) {
            scrollTargetBehavior(.viewAligned)
        } else {
            self
        }
    }

    /// `contentMargins(_:_:for: .scrollContent)` (iOS 17) for the top or bottom edge. Before that,
    /// an empty inset reserves the same room.
    @ViewBuilder
    func compatContentMargins(_ edges: Edge.Set, _ length: CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            contentMargins(edges, length, for: .scrollContent)
        } else if edges.contains(.bottom) {
            safeAreaInset(edge: .bottom, spacing: 0) { Color.clear.frame(height: length) }
        } else if edges.contains(.top) {
            safeAreaInset(edge: .top, spacing: 0) { Color.clear.frame(height: length) }
        } else {
            self
        }
    }

    /// `safeAreaPadding(_:)` (iOS 17): plain padding before it.
    @ViewBuilder
    func compatSafeAreaPadding(_ insets: EdgeInsets) -> some View {
        if #available(iOS 17.0, *) {
            safeAreaPadding(insets)
        } else {
            padding(insets)
        }
    }

    /// `listSectionSpacing(0)` (iOS 17); default spacing before.
    @ViewBuilder
    func compatListSectionSpacingZero() -> some View {
        if #available(iOS 17.0, *) {
            listSectionSpacing(0)
        } else {
            self
        }
    }

    /// `alignmentGuide(.listRowSeparatorLeading, ...)` (iOS 16); the separator keeps its default
    /// leading inset before.
    @ViewBuilder
    func compatListRowSeparatorLeading(_ computeValue: @escaping (ViewDimensions) -> CGFloat) -> some View {
        if #available(iOS 16.0, *) {
            alignmentGuide(.listRowSeparatorLeading, computeValue: computeValue)
        } else {
            self
        }
    }
}

/// Clears the background of the table view that sits beside this (invisible) view in the hierarchy.
private struct TableBackgroundClearer: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        // After layout, when the table view is in the hierarchy.
        DispatchQueue.main.async { [weak uiView] in
            guard var ancestor = uiView?.superview else { return }
            for _ in 0..<8 {
                if let table = Self.firstTable(in: ancestor) {
                    table.backgroundColor = .clear
                    return
                }
                guard let next = ancestor.superview else { return }
                ancestor = next
            }
        }
    }

    private static func firstTable(in view: UIView) -> UITableView? {
        if let table = view as? UITableView { return table }
        for subview in view.subviews {
            if let table = firstTable(in: subview) { return table }
        }
        return nil
    }
}

// MARK: - Sizing

public extension View {
    /// `containerRelativeFrame(.horizontal) { length, _ in transform(length) }` (iOS 17). Before that
    /// the screen's width stands in for the container's, which these sheets fill.
    @ViewBuilder
    func compatContainerRelativeWidth(_ transform: @escaping (CGFloat) -> CGFloat) -> some View {
        if #available(iOS 17.0, *) {
            containerRelativeFrame(.horizontal) { length, _ in transform(length) }
        } else {
            frame(width: transform(UIScreen.main.bounds.width))
        }
    }

    /// Reports a value derived from this view's geometry whenever it changes, as `onGeometryChange`
    /// (iOS 16+, back-deployed) does; read through a preference so it works on iOS 15.
    func compatOnGeometryChange<T: Equatable>(
        for type: T.Type,
        of transform: @escaping (GeometryProxy) -> T,
        action: @escaping (T) -> Void
    ) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(key: GeometryValueKey<T>.self, value: transform(proxy))
            }
        )
        .onPreferenceChange(GeometryValueKey<T>.self) { value in
            if let value { action(value) }
        }
    }
}

private struct GeometryValueKey<T: Equatable>: PreferenceKey {
    static var defaultValue: T? { nil }
    static func reduce(value: inout T?, nextValue: () -> T?) {
        if let next = nextValue() { value = next }
    }
}

// MARK: - Feedback and symbols

public extension View {
    /// `sensoryFeedback(.selection, trigger:)` (iOS 17); a UIKit selection tick before.
    @ViewBuilder
    func compatSelectionFeedback<T: Equatable>(trigger: T) -> some View {
        if #available(iOS 17.0, *) {
            sensoryFeedback(.selection, trigger: trigger)
        } else {
            onChange(of: trigger) { _ in UISelectionFeedbackGenerator().selectionChanged() }
        }
    }

    /// `symbolEffect(.variableColor.iterative, isActive:)` (iOS 17); a still symbol before.
    @ViewBuilder
    func compatVariableColorIterative(isActive: Bool) -> some View {
        if #available(iOS 17.0, *) {
            symbolEffect(.variableColor.iterative, isActive: isActive)
        } else {
            self
        }
    }

    /// `symbolEffect(.pulse, options: .repeating)` (iOS 17).
    @ViewBuilder
    func compatRepeatingPulse() -> some View {
        if #available(iOS 17.0, *) {
            symbolEffect(.pulse, options: .repeating)
        } else {
            self
        }
    }

    /// `contentTransition(.symbolEffect(.replace))` (iOS 17).
    @ViewBuilder
    func compatSymbolReplaceTransition() -> some View {
        if #available(iOS 17.0, *) {
            contentTransition(.symbolEffect(.replace))
        } else {
            self
        }
    }

    /// `contentTransition(.numericText(value:))` (iOS 17).
    @ViewBuilder
    func compatNumericTextTransition(value: Double) -> some View {
        if #available(iOS 17.0, *) {
            contentTransition(.numericText(value: value))
        } else {
            self
        }
    }

    /// `fontWeight(_:)` (iOS 16+; `Text`'s own `.fontWeight(_:)` is iOS 13+ and unaffected, so plain
    /// text doesn't need this). Used here only to weight an SF Symbol `Image`; before iOS 16 there's
    /// no way to recover the base font such an `Image` would otherwise inherit in order to re-apply
    /// it with a weight, so this is a no-op and the symbol draws at its regular weight.
    @ViewBuilder
    func compatFontWeight(_ weight: Font.Weight?) -> some View {
        if #available(iOS 16.0, *) {
            fontWeight(weight)
        } else {
            self
        }
    }
}

// MARK: - Animation presets (iOS 17)

public extension Animation {
    static var compatSnappy: Animation { compatSnappy(duration: 0.5) }

    static func compatSnappy(duration: Double) -> Animation {
        if #available(iOS 17.0, *) { return .snappy(duration: duration) }
        return .spring(response: duration, dampingFraction: 0.9)
    }

    static func compatSmooth(duration: Double) -> Animation {
        if #available(iOS 17.0, *) { return .smooth(duration: duration) }
        return .easeInOut(duration: duration)
    }

    static func compatSpring(duration: Double) -> Animation {
        if #available(iOS 17.0, *) { return .spring(duration: duration) }
        return .spring(response: duration, dampingFraction: 1)
    }
}

// MARK: - Navigation bar

public extension View {
    /// `toolbarBackground(.visible / .hidden, for: .navigationBar)` (iOS 16). On iOS 15 the bar's
    /// appearance is set through UIKit while this page is shown.
    @ViewBuilder
    func compatNavigationBarBackground(visible: Bool) -> some View {
        if #available(iOS 16.0, *) {
            toolbarBackground(visible ? Visibility.visible : Visibility.hidden, for: .navigationBar)
        } else {
            background(NavigationBarBackground(visible: visible))
        }
    }
}

private struct NavigationBarBackground: UIViewControllerRepresentable {
    let visible: Bool

    func makeUIViewController(context: Context) -> Probe { Probe(visible: visible) }

    func updateUIViewController(_ controller: Probe, context: Context) {
        controller.visible = visible
        controller.apply()
    }

    final class Probe: UIViewController {
        var visible: Bool

        init(visible: Bool) {
            self.visible = visible
            super.init(nibName: nil, bundle: nil)
            view.isUserInteractionEnabled = false
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            apply()
        }

        func apply() {
            guard let bar = navigationController?.navigationBar else { return }
            let appearance = UINavigationBarAppearance()
            if visible {
                appearance.configureWithDefaultBackground()
            } else {
                appearance.configureWithTransparentBackground()
            }
            bar.standardAppearance = appearance
            bar.scrollEdgeAppearance = appearance
            bar.compactAppearance = appearance
        }
    }
}

// MARK: - onChange (iOS 17 forms)

private final class PreviousValue<Value> {
    var value: Value?
}

private struct CompatOnChange<Value: Equatable>: ViewModifier {
    let value: Value
    let initial: Bool
    let action: (Value, Value) -> Void

    @State private var previous = PreviousValue<Value>()

    func body(content: Content) -> some View {
        content
            .onAppear {
                if previous.value == nil {
                    previous.value = value
                    if initial { action(value, value) }
                }
            }
            .onChange(of: value) { new in
                let old = previous.value ?? new
                previous.value = new
                action(old, new)
            }
    }
}

public extension View {
    /// `onChange(of:initial:_:)` with the old and the new value (iOS 17 form).
    @ViewBuilder
    func compatOnChange<Value: Equatable>(
        of value: Value,
        initial: Bool = false,
        _ action: @escaping (_ oldValue: Value, _ newValue: Value) -> Void
    ) -> some View {
        if #available(iOS 17.0, *) {
            onChange(of: value, initial: initial, action)
        } else {
            modifier(CompatOnChange(value: value, initial: initial, action: action))
        }
    }

    /// `onChange(of:initial:_:)` with no parameters (iOS 17 form).
    @ViewBuilder
    func compatOnChange<Value: Equatable>(
        of value: Value,
        initial: Bool = false,
        _ action: @escaping () -> Void
    ) -> some View {
        if #available(iOS 17.0, *) {
            onChange(of: value, initial: initial, action)
        } else {
            modifier(CompatOnChange(value: value, initial: initial, action: { _, _ in action() }))
        }
    }
}

// MARK: - Presentation and accessibility odds and ends

public extension View {
    /// `presentationCompactAdaptation(.popover)` (iOS 16.4): keeps a popover a popover on iPhone.
    /// Before that an iPhone shows it as a sheet.
    @ViewBuilder
    func compatPresentationCompactAdaptationPopover() -> some View {
        if #available(iOS 16.4, *) {
            presentationCompactAdaptation(.popover)
        } else {
            self
        }
    }

    /// One named VoiceOver action, present only when `isEnabled` (the iOS 16 `accessibilityActions`
    /// builder with a conditional `Button` does the same job).
    @ViewBuilder
    func compatAccessibilityAction(named name: String, isEnabled: Bool, _ handler: @escaping () -> Void) -> some View {
        if isEnabled {
            accessibilityAction(named: Text(name), handler)
        } else {
            self
        }
    }
}

// MARK: - withAnimation completion (iOS 17 form)

/// `withAnimation(_:completionCriteria:_:completion:)` (iOS 17): runs `completion` once the
/// animation finishes. `CATransaction`'s own completion block does the same job back to iOS 10 —
/// it fires once every animation committed inside the transaction (SwiftUI's included) finishes —
/// so this drops `completionCriteria` and always waits for the full animation, which is only a
/// difference from `.logicallyComplete` for a spring that overshoots its target.
public func compatWithAnimation<Result>(
    _ animation: Animation? = .default,
    completion: @escaping () -> Void,
    _ body: () throws -> Result
) rethrows -> Result {
    CATransaction.begin()
    CATransaction.setCompletionBlock(completion)
    defer { CATransaction.commit() }
    return try withAnimation(animation, body)
}
#endif
