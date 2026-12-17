import BitChordCore
import SwiftUI

/// The welcome pages (ports ui/onboarding/OnboardingScreen.kt): the Listen Together name, then
/// YouTube sign-in. Both pages can be skipped, and the screen is shown once.
///
/// Android's copy and controls, on a wall of covers instead of its colour mesh: the chart's
/// covers fill the screen behind both pages, shaded where the text sits, and stay put while the
/// pages slide. A phone has the heading at the top and the actions at the foot. A wide window
/// keeps them together as one group centred at the foot, and the covers fill the window behind
/// it. On both, the page's colour comes up slowly from the foot, so the covers fade into the
/// actions rather than stop above them.
struct OnboardingScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.horizontalSizeClass) private var widthClass

    /// Called once the welcome is over, however it ended.
    let onFinish: () -> Void

    @State private var pages: [Welcome.Page] = []
    @State private var page: Welcome.Page = .name
    @State private var name = ""
    @State private var signingIn = false
    /// The stretch each page leaves free between its heading and its actions, top to bottom.
    @State private var gaps: [Welcome.Page: ClosedRange<CGFloat>] = [:]
    @State private var covers: [UIImage] = []
    /// A phone too narrow for the full-size heading and margins.
    @State private var narrow = false
    /// The window is wider than it is tall, the keyboard not counted.
    @State private var sideways = false
    /// Where each page's actions begin, under its heading, as the hidden copies report it.
    @State private var forms: [Welcome.Page: CGFloat] = [:]
    @FocusState private var nameFocused: Bool
    /// Never set: the hidden copy of the name field must not share the real one's focus.
    @FocusState private var measuringFocused: Bool

    var body: some View {
        TabView(selection: $page) {
            ForEach(pages, id: \.self) { shown in
                scaffold(shown) { content(of: shown, measuring: false) }
                    // On the centre line there is no leading edge of the text to hang Back
                    // from, so it takes the window's, where a navigation bar would put it.
                    .overlay(alignment: .topLeading) {
                        if centred, shown == .signIn {
                            back
                                .padding(.leading, 24)
                                .padding(.top, 12)
                                .accessibilitySortPriority(1)
                        }
                    }
                    .tag(shown)
            }
        }
        .tabViewStyle(.page(indexDisplayMode: .never))
        // Only the page on screen is kept laid out, so the room the pages leave for the covers is
        // read from hidden copies of them all: it is known before a page is first reached, and it
        // still follows the keyboard once the page that raised it has slid away.
        .background {
            ForEach(pages, id: \.self) { shown in
                scaffold(shown) { content(of: shown, measuring: true) }
            }
            .hidden()
            .accessibilityHidden(true)
        }
        .background { backdrop }
        .background(Color(.systemBackground))
        .onGeometryChange(for: Bool.self) { $0.size.width < 380 } action: { narrow = $0 }
        .onGeometryChange(for: Bool.self) {
            $0.size.width > $0.size.height + $0.safeAreaInsets.top + $0.safeAreaInsets.bottom
        } action: { sideways = $0 }
        .interactiveDismissDisabled()
        .task { covers = await WelcomeCovers.load() }
        .onAppear {
            pages = Welcome.pages(signedIn: model.accounts.isSignedIn)
            name = model.partyStore.nickname
        }
        .onChange(of: page) { nameFocused = false }
        // A sign-in made here ends the welcome, as on Android. A saved session restoring after the
        // pages appeared (the account manager restores asynchronously) ends it too when the sign-in
        // page is showing; seen from the name page it only drops that page, keeping the typed name.
        .onChange(of: model.accounts.isSignedIn) { _, signedIn in
            guard signedIn else { return }
            switch Welcome.restore(whenSignedIn: signingIn, on: page) {
            case .finish:
                finish()
            case .keepNamePage:
                pages = Welcome.pages(signedIn: true)
            }
        }
        .sheet(isPresented: $signingIn) {
            GoogleSignInScreen()
                .environment(model)
                .environment(router)
                .presentationDetents([.large])
        }
    }

    private var wide: Bool { widthClass == .regular }
    private var sideInset: CGFloat { wide ? 72 : narrow ? 22 : 28 }
    /// How wide the actions run in a wide window.
    private static let columnWidth: CGFloat = 520
    /// A wide window on its side gives the heading room to stay on one line, which leaves the
    /// covers more of the little height there is.
    private var groupWidth: CGFloat { centred ? 760 : Self.columnWidth }
    /// A wide window on its side sets everything on its centre line: the heading runs wider
    /// than the actions there, and a shared leading edge would leave one of them off it.
    private var centred: Bool { wide && sideways }
    /// What a wide window puts between Back and its heading.
    private static let backGap: CGFloat = 20

    /// The column both pages are laid out in, capped so an iPad doesn't stretch it. It scrolls
    /// only when the text or the keyboard leaves too little room.
    private func scaffold(_ shown: Welcome.Page, @ViewBuilder content: () -> some View) -> some View {
        let column = VStack(alignment: .leading, spacing: 0, content: content)
        return GeometryReader { proxy in
            ScrollView {
                column
                    .padding(.horizontal, sideInset)
                    // With the keyboard up a wide window has no height to spare under the last
                    // button; a phone with no home indicator has nothing else under it.
                    .padding(.bottom, wide
                        ? (nameFocused ? 16 : sideways ? 44 : 64)
                        : (proxy.safeAreaInsets.bottom == 0 ? 16 : 8))
                    .frame(maxWidth: groupWidth + 2 * sideInset)
                    .frame(maxWidth: .infinity, minHeight: proxy.size.height)
                    .contentShape(Rectangle())
                    .onTapGesture { nameFocused = false }
            }
            .scrollBounceBehavior(.basedOnSize)
            .scrollDismissesKeyboard(.interactively)
        }
        .coordinateSpace(.named(Self.pageSpace))
    }

    private func title(_ text: String) -> some View {
        WelcomeTitle(text: text, size: wide ? (sideways ? 40 : 52) : narrow ? 34 : 40)
            .onCentreLine(centred)
    }

    @ViewBuilder
    private func content(of shown: Welcome.Page, measuring: Bool) -> some View {
        switch shown {
        case .name: namePage(measuring: measuring)
        case .signIn: signInPage(measuring: measuring)
        }
    }

    @ViewBuilder
    private func namePage(measuring: Bool) -> some View {
        if wide {
            gap(on: .name, measuring: measuring)
            title(L10n.onboardingTitle)
            actions(of: .name, measuring: measuring) { nameForm(measuring: measuring) }
        } else {
            // As far down as the sign-in page's, which has Back above it: the two swap in place.
            title(L10n.onboardingTitle)
                .padding(.top, narrow ? 64 : 80)
            gap(on: .name, measuring: measuring)
            nameForm(measuring: measuring)
        }
    }

    @ViewBuilder
    private func nameForm(measuring: Bool) -> some View {
        Text(L10n.onboardingNamePrompt)
            .font(.headline)
            .fixedSize(horizontal: false, vertical: true)
            .onCentreLine(centred)
            .padding(.top, wide ? 28 : 0)
        nameField(measuring: measuring)
            .padding(.top, 12)
        Text(L10n.onboardingNameFooter)
            .font(.subheadline)
            .foregroundStyle(Color.primary.opacity(0.66))
            // Its own height at any text size: the page scrolls before a line is cut.
            .fixedSize(horizontal: false, vertical: true)
            .onCentreLine(centred)
            .padding(.top, 10)
        Button(L10n.onboardingNext, action: next)
            .buttonStyle(WelcomePillStyle())
            .disabled(trimmedName.isEmpty)
            .padding(.top, 28)
        skipButton(L10n.later, action: advance)
    }

    private var back: some View {
        Button { show(.name) } label: {
            Label(L10n.onboardingBack, systemImage: "chevron.backward")
                .labelStyle(.iconOnly)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                // It sits on the covers themselves: a ground of the page's colour over a
                // material, and an edge, so it reads the same whatever passes behind.
                .background(Color(.systemBackground).opacity(0.5), in: Circle())
                .background(.regularMaterial, in: Circle())
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.28), lineWidth: 1))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func signInPage(measuring: Bool) -> some View {
        if wide {
            gap(on: .signIn, measuring: measuring)
            if !centred { back.padding(.bottom, Self.backGap) }
            title(L10n.onboardingConnectTitle)
            actions(of: .signIn, measuring: measuring) { signInForm }
        } else {
            back
                .padding(.top, narrow ? 8 : 16)
                .padding(.bottom, narrow ? 12 : 20)
            title(L10n.onboardingConnectTitle)
            gap(on: .signIn, measuring: measuring)
            signInForm
        }
    }

    private var signInForm: some View {
        VStack(alignment: .leading, spacing: 0) {
            // Beside the button it explains, as the name page's field sits above Next.
            Text(L10n.onboardingConnectBody)
                .font(.body)
                .foregroundStyle(Color.primary.opacity(0.72))
                .fixedSize(horizontal: false, vertical: true)
                .onCentreLine(centred)
                .padding(.top, wide ? 14 : 0)
                .padding(.bottom, 20)
            Button { signingIn = true } label: {
                HStack(spacing: 10) {
                    Image("GoogleG")
                        .resizable()
                        .frame(width: 20, height: 20)
                        .accessibilityHidden(true)
                    Text(L10n.onboardingSignInGoogle)
                }
            }
            .buttonStyle(WelcomePillStyle())
            skipButton(L10n.onboardingSkipSignIn, action: finish)
        }
    }

    /// A wide window's actions, held to their own width and centred under a heading that may run wider, and
    /// reporting where they begin so the shade can be dark enough by the first small line.
    @ViewBuilder
    private func actions(of shown: Welcome.Page, measuring: Bool, @ViewBuilder form: () -> some View) -> some View {
        let stack = VStack(alignment: .leading, spacing: 0, content: form)
            .frame(maxWidth: Self.columnWidth, alignment: .leading)
            // Centred in the window where the heading runs wider than they do.
            .frame(maxWidth: .infinity)
        if measuring {
            stack.onGeometryChange(for: CGFloat.self) { $0.frame(in: .named(Self.pageSpace)).minY } action: { forms[shown] = $0 }
        } else {
            stack
        }
    }

    /// The name, set in the heading's own weight so what you type reads as part of the page rather
    /// than a form on top of it.
    private func nameField(measuring: Bool) -> some View {
        TextField(L10n.onboardingNameHint, text: $name,
                  prompt: Text(L10n.onboardingNameHint).foregroundStyle(Color.primary.opacity(0.5)))
            .font(.title.weight(.heavy))
            .tint(.primary)
            .textContentType(.nickname)
            .textInputAutocapitalization(.words)
            .autocorrectionDisabled()
            .submitLabel(.next)
            .focused(measuring ? $measuringFocused : $nameFocused)
            .onChange(of: name) { _, value in name = String(value.prefix(80)) }
            .onSubmit(next)
            .padding(.horizontal, 24)
            .frame(minHeight: 64)
            .background(Color.primary.opacity(0.14), in: Capsule())
            // Its own ground under the tint: covers pass behind it.
            .background(Color(.systemBackground).opacity(0.5), in: Capsule())
            // A fine edge, so the empty field doesn't read as a second disabled button.
            .overlay(Capsule().strokeBorder(Color.primary.opacity(0.18), lineWidth: 1))
            .contentShape(Capsule())
            .onTapGesture { nameFocused = true }
    }

    private func skipButton(_ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.body)
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.top, 8)
    }

    // MARK: - The covers

    private static let pageSpace = "welcome.page"

    /// The room a page leaves between its heading and its actions, reported by the hidden copies
    /// so the covers can show in what every page leaves free.
    @ViewBuilder
    private func gap(on shown: Welcome.Page, measuring: Bool) -> some View {
        let room = Color.clear.frame(minHeight: 32, maxHeight: .infinity)
        if measuring {
            room.onGeometryChange(for: ClosedRange<CGFloat>.self) { proxy in
                let frame = proxy.frame(in: .named(Self.pageSpace))
                return frame.minY...max(frame.minY, frame.maxY)
            } action: { gaps[shown] = $0 }
        } else {
            room
        }
    }

    private var backdrop: some View {
        let band = gaps[page]
        // A wide window's heading begins under Back, where the page has it there.
        let lead = wide && !centred && page == .signIn ? 44 + Self.backGap : 0
        let text = (band?.upperBound ?? 0) + lead
        return ZStack {
            WelcomeCoverWall(covers: covers)
                .ignoresSafeArea()
            WelcomeShade(
                top: band?.lowerBound ?? 0, bottom: text,
                // A wide window's small print starts under its heading; a phone's is the text.
                small: wide ? max((forms[page] ?? text) + 14, text) : text,
                long: wide
            )
            // The shade follows the page: each leaves the covers a different stretch.
            .animation(reduceMotion ? nil : .smooth(duration: 0.4), value: page)
        }
        .opacity(band == nil || covers.isEmpty ? 0 : 1)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.35), value: covers.isEmpty)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Moving on

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func show(_ next: Welcome.Page) {
        withAnimation(reduceMotion ? nil : .smooth(duration: 0.4)) { page = next }
    }

    private func next() {
        guard !trimmedName.isEmpty else { return }
        advance()
    }

    /// Saves a name if one was typed, then moves on: to sign-in, or out when there is none to ask.
    private func advance() {
        nameFocused = false
        if !trimmedName.isEmpty { model.partyStore.setNickname(trimmedName) }
        if pages.count > 1 {
            show(.signIn)
        } else {
            finish()
        }
    }

    private func finish() {
        if !trimmedName.isEmpty { model.partyStore.setNickname(trimmedName) }
        Welcome.finish()
        onFinish()
    }
}

/// Replay's heading, scaled up: the one line each page exists to say.
private struct WelcomeTitle: View {
    let text: String
    /// The size at the standard text setting; it grows with the reader's, to a point.
    let size: CGFloat
    @ScaledMetric(relativeTo: .largeTitle) private var scale = 1.0

    var body: some View {
        Text(named)
            .font(.system(size: size * min(scale, 1.6), weight: .heavy))
            .tracking(-0.02 * size)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    /// The app's name in its own colour, wherever the translation puts it.
    private var named: AttributedString {
        var string = AttributedString(text)
        if let name = string.range(of: "BitChord") { string[name].foregroundColor = .accentColor }
        return string
    }
}

private extension View {
    /// Text set on the window's centre line, every wrapped line of it, or left as it lies.
    func onCentreLine(_ centred: Bool) -> some View {
        multilineTextAlignment(centred ? .center : .leading)
            .frame(maxWidth: centred ? .infinity : nil)
    }
}

/// The page's own colour over the covers, running down the page. It comes up slowly from the
/// foot: the covers show through behind the first of the text there, are nearly gone by the
/// small print and gone by the buttons. A phone's heading is at the top, so there it is also
/// steady behind that and eases off under it.
private struct WelcomeShade: View, Animatable {
    /// The stretch above the text at the foot, top and bottom, in the page's coordinates.
    var top: CGFloat
    var bottom: CGFloat
    /// Where the small print at the foot begins.
    var small: CGFloat
    /// A wide window: the heading is at the foot too, and the shade rises to it from far up.
    var long = false

    var animatableData: AnimatablePair<CGFloat, AnimatablePair<CGFloat, CGFloat>> {
        get { AnimatablePair(top, AnimatablePair(bottom, small)) }
        set { top = newValue.first; bottom = newValue.second.first; small = newValue.second.second }
    }

    private typealias Stop = (at: CGFloat, strength: Double)

    var body: some View {
        GeometryReader { proxy in
            let height = max(proxy.size.height, 1)
            let stops = long ? rising(in: height) : banded(in: height)
            let page = Color(.systemBackground)
            LinearGradient(
                stops: stops.map { .init(color: page.opacity($0.strength), location: min(max($0.at / height, 0), 1)) },
                startPoint: .top, endPoint: .bottom
            )
            // Past the safe area, where the wall runs on and the gradient does not.
            .overlay(alignment: .top) {
                if long {
                    // The status bar's own shade, whatever the rest is doing under it.
                    LinearGradient(
                        stops: [.init(color: page.opacity(0.66), location: 0), .init(color: page.opacity(0.66), location: 400.0 / 480),
                                .init(color: page.opacity(0), location: 1)],
                        startPoint: .top, endPoint: .bottom
                    )
                    .frame(height: 480).offset(y: -400)
                } else {
                    page.opacity(stops[0].strength).frame(height: 400).offset(y: -400)
                }
            }
            .overlay(alignment: .bottom) { page.frame(height: 400).offset(y: 400) }
        }
    }

    private func banded(in height: CGFloat) -> [Stop] {
        let middle = (top + bottom) / 2
        // With little room between the heading and the text below, the two shades meet: the
        // covers between them are held down rather than left as a bright stripe.
        let least = Double(min(max((220 - (bottom - top)) / 220, 0), 1)) * 0.6
        // A heading above the stretch needs the covers held down behind it; with none there,
        // only the status bar does.
        let head: [Stop] = top > 120
            ? [(0, 0.92), (top - 96, 0.84), (top + 8, 0.78), (min(top + 60, middle), max(0.42, least)),
               (min(top + 112, middle), max(0.12, least)), (min(top + 150, middle), least)]
            : [(0, 0.9), (top, 0.45), (min(top + 80, middle), least)]
        // The rise to the text is as long as the free stretch has room for.
        let run = min(280, bottom - middle) / 280
        return head + [
            (bottom - 280 * run, least), (bottom - 190 * run, max(0.14, least)), (bottom - 100 * run, max(0.4, least)),
            (bottom - 36 * run, 0.7), (bottom, 0.88), (bottom + 50, 0.95), (bottom + 110, 0.99), (bottom + 170, 1),
            (max(height, bottom + 170), 1),
        ]
    }

    private func rising(in height: CGFloat) -> [Stop] {
        let heading = bottom
        let smallPrint = max(small, heading + 40)
        // From well up the window where there is the height, from nearer the heading where the
        // keyboard has taken it.
        let start = max(min(height * 0.38, heading - 240), heading * 0.2)
        return [
            (start, 0), ((start + heading) / 2, 0.3), (heading - (heading - start) / 6, 0.58), (heading, 0.68),
            (smallPrint, 0.92), (smallPrint + 110, 0.985), (smallPrint + 180, 1), (max(height, smallPrint + 180), 1),
        ]
    }
}

/// A full-width capsule in the text's own colour, the way Apple Music's welcome does it. Disabled
/// it is the name field's quiet fill, and fills in once there is something to send.
private struct WelcomePillStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(isEnabled ? Color(.systemBackground) : Color.primary.opacity(0.4))
            .padding(.horizontal, 24)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, minHeight: 56)
            .background(Color.primary.opacity(isEnabled ? 1 : 0.14), in: Capsule())
            // A press shrinks the button; with Reduce Motion it dims instead.
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.97 : 1)
            .opacity(configuration.isPressed && reduceMotion ? 0.7 : 1)
            .animation(reduceMotion ? .easeOut(duration: 0.15) : .snappy(duration: 0.2), value: configuration.isPressed)
            .animation(.easeOut(duration: 0.18), value: isEnabled)
            .contentShape(Capsule())
    }
}
