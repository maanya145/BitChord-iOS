// Monochrome sliding-pill segmented control (PillSegmentedControl.kt), equal-width when it fits and scrollable with edge fades when it overflows.

import BitChordCore
import SwiftUI
import UIKit

/// One segment inside ``PillSegmentedControl``.
struct PillSegmentedOption<Value: Hashable>: Identifiable {
    let value: Value
    let title: String
    var enabled: Bool = true
    var accessibilityIdentifier: String?

    var id: Value { value }
}

/// Monochrome sliding-pill segmented switcher matching Android's `PillSegmentedControl`.
///
/// Uses an equal-width track whenever all segments fit at their natural single-line width; when
/// segments overflow (such as six YouTube filter tabs on an iPhone), switches to a horizontally
/// scrollable pill strip with 28 pt fading edges on clipped sides.
struct PillSegmentedControl<Value: Hashable>: View {
    let options: [PillSegmentedOption<Value>]
    let selection: Value
    var highContrast = false
    let onSelect: (Value) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(AppSettings.self) private var settings: AppSettings?

    @Namespace private var pillNamespace
    @State private var containerWidth: CGFloat = 0
    @State private var scrollLeftFade: CGFloat = 0
    @State private var scrollRightFade: CGFloat = 0

    private static var trackPadding: CGFloat { 4 }
    private static var labelHorizontalPadding: CGFloat { 18 }
    private static var labelVerticalPadding: CGFloat { 8 }
    private static var edgeFadeWidth: CGFloat { 28 }

    private var reduceMotion: Bool {
        systemReduceMotion || (settings?.reduceAnimation ?? false)
    }

    private var selectionAnimation: Animation? {
        reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.8)
    }

    private var trackColor: Color {
        colorScheme == .dark
            ? Color(white: highContrast ? 0.13 : 0.08).opacity(0.84)
            : Color(red: 0x76 / 255, green: 0x76 / 255, blue: 0x80 / 255).opacity(0.12)
    }

    private var pillColor: Color {
        colorScheme == .dark
            ? Color(white: highContrast ? 0.42 : 0.22).opacity(0.88)
            : .white
    }

    private var shouldScroll: Bool {
        guard options.count > 1, containerWidth > 0 else { return false }
        let font = UIFont.systemFont(
            ofSize: UIFont.preferredFont(forTextStyle: .subheadline).pointSize,
            weight: .semibold
        )
        let maxSegmentWidth = options
            .map {
                ceil(($0.title as NSString).size(withAttributes: [.font: font]).width) + 2 + Self.labelHorizontalPadding * 2
            }
            .max() ?? 0
        return maxSegmentWidth * CGFloat(options.count) + Self.trackPadding * 2 > containerWidth
    }

    var body: some View {
        Group {
            if shouldScroll {
                scrollableRow
            } else {
                equalWidthRow
            }
        }
        .liquidGlassSurface(in: Capsule(style: .continuous), interactive: false, tint: trackColor)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width in
            containerWidth = width
        }
        .accessibilityElement(children: .contain)
    }

    private var equalWidthRow: some View {
        HStack(spacing: 0) {
            ForEach(options) { option in
                segmentButton(for: option, equalWidth: true)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(Self.trackPadding)
        .animation(selectionAnimation, value: selection)
    }

    private var scrollableRow: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 2) {
                    ForEach(options) { option in
                        segmentButton(for: option, equalWidth: false)
                            .id(option.value)
                    }
                }
                .padding(Self.trackPadding)
                .animation(selectionAnimation, value: selection)
                .onGeometryChange(for: CGRect.self, of: { $0.frame(in: .named("pillScroll")) }) { frame in
                    let leftOverflow = max(0, -frame.minX)
                    let rightOverflow = max(0, frame.maxX - containerWidth)
                    scrollLeftFade = leftOverflow > 2 ? Self.edgeFadeWidth : 0
                    scrollRightFade = rightOverflow > 2 ? Self.edgeFadeWidth : 0
                }
            }
            .coordinateSpace(name: "pillScroll")
            .frame(maxWidth: .infinity, alignment: .leading)
            .mask(scrollableMask)
            .onAppear {
                proxy.scrollTo(selection, anchor: .center)
            }
            .onChange(of: selection) { _, newValue in
                if let selectionAnimation {
                    withAnimation(selectionAnimation) {
                        proxy.scrollTo(newValue, anchor: .center)
                    }
                } else {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
        }
    }

    @ViewBuilder
    private func segmentButton(for option: PillSegmentedOption<Value>, equalWidth: Bool) -> some View {
        let selected = option.value == selection
        Button {
            guard option.enabled else { return }
            if selection != option.value {
                Haptics.shared.play(.tick)
            }
            onSelect(option.value)
        } label: {
            Text(option.title)
                .font(.subheadline.weight(selected ? .semibold : .medium))
                .foregroundStyle(selected || highContrast ? Color.primary : Color.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: !equalWidth, vertical: false)
                .padding(.horizontal, Self.labelHorizontalPadding)
                .padding(.vertical, Self.labelVerticalPadding)
                .frame(maxWidth: equalWidth ? .infinity : nil)
                .background {
                    if selected {
                        let selectedShape = Capsule(style: .continuous)
                        selectedShape
                            .fill(pillColor)
                            .overlay(
                                selectedShape.strokeBorder(
                                    colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.08),
                                    lineWidth: 0.65
                                )
                            )
                            .shadow(
                                color: colorScheme == .light ? Color.black.opacity(0.08) : .black.opacity(0.32),
                                radius: 3,
                                y: 1
                            )
                            .matchedGeometryEffect(id: "pill", in: pillNamespace)
                    }
                }
                .contentShape(Capsule(style: .continuous))
                .opacity(option.enabled ? 1 : 0.3)
        }
        .buttonStyle(.plain)
        .disabled(!option.enabled)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
        .modifier(OptionalAccessibilityIdentifier(identifier: option.accessibilityIdentifier))
    }

    private struct OptionalAccessibilityIdentifier: ViewModifier {
        let identifier: String?

        @ViewBuilder
        func body(content: Content) -> some View {
            if let identifier {
                content.accessibilityIdentifier(identifier)
            } else {
                content
            }
        }
    }

    private var scrollableMask: some View {
        GeometryReader { proxy in
            let width = max(proxy.size.width, 1)
            let leftStop = min(0.45, scrollLeftFade / width)
            let rightStop = max(0.55, 1 - (scrollRightFade / width))
            LinearGradient(
                stops: [
                    .init(color: scrollLeftFade > 0 ? .clear : .black, location: 0),
                    .init(color: .black, location: leftStop),
                    .init(color: .black, location: rightStop),
                    .init(color: scrollRightFade > 0 ? .clear : .black, location: 1),
                ],
                startPoint: .leading,
                endPoint: .trailing
            )
        }
    }
}
