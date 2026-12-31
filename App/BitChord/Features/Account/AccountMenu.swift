import BitChordCore
import InnerTube
import SwiftUI
import UIKit

/// The account and profile selector (ports ui/components/AccountProfileSelector.kt) as the system's
/// own menu. It opens from the top bar's photo, the account card and "Listen as".
///
/// Each login lists its profiles with a check on the active one. Below them: add an account, sign
/// one out (asked first), and Settings.
struct AccountMenu<Label: View>: View {
    let identity: AccountIdentity
    /// Off on the account page, which is already inside Settings.
    var showsSettings = true
    @ViewBuilder let label: () -> Label

    @Environment(AppModel.self) private var model
    @Environment(AppRouter.self) private var router
    /// Round photos by address: a system menu draws only ready pictures.
    @State private var photos: [String: UIImage] = [:]
    @State private var signingOut: GoogleAccountSession?

    var body: some View {
        Menu {
            ForEach(identity.accounts) { account in
                Section(ProfileSelectorText.accountHeading(account)) {
                    ForEach(account.profiles) { row(account, $0) }
                }
            }
            Section {
                Button(L10n.addAccount, systemImage: "plus") { router.present(.googleSignIn) }
                signOutRows
                if showsSettings {
                    Button(L10n.settings, systemImage: AppSymbol.settings) { router.openSettings() }
                }
            }
        } label: {
            label()
        }
        // With each page that shows the photo: it asks YouTube only while the list is not known yet.
        // Not in the menu's content, whose `.task` runs when the bar is built and never on opening.
        .task { await model.accounts.loadChannels() }
        .task(id: identity.accounts) {
            let loaded = await Self.photos(of: identity.accounts)
            // A list that changed meanwhile has its own load running.
            if !Task.isCancelled { photos = loaded }
        }
        .signOutQuestion($signingOut)
    }

    private func row(_ account: GoogleAccountSession, _ profile: YouTubeProfile) -> some View {
        let active = account.accountId == identity.activeAccountId && profile.profileId == identity.activeProfileId
        return Toggle(isOn: Binding(get: { active }, set: { _ in
            Haptics.shared.play(.select)
            Task { await model.accounts.selectProfile(accountId: account.accountId, profileId: profile.profileId) }
        })) {
            Text(profile.name)
            Text(ProfileSelectorText.profileSubtitle(profile))
            if let photo = profile.avatar.flatMap({ photos[$0] }) {
                Image(uiImage: photo).renderingMode(.original)
            } else {
                Image(systemName: "person.crop.circle")
            }
        }
    }

    /// One login signs out directly; with more, the row opens the list of them.
    @ViewBuilder
    private var signOutRows: some View {
        let symbol = "rectangle.portrait.and.arrow.right"
        if identity.accounts.count == 1 {
            Button(L10n.signOut, systemImage: symbol) { signingOut = identity.accounts[0] }
        } else if !identity.accounts.isEmpty {
            Menu(L10n.signOut, systemImage: symbol) {
                ForEach(identity.accounts) { account in
                    Button(ProfileSelectorText.accountHeading(account)) { signingOut = account }
                }
            }
        }
    }

    private static func photos(of accounts: [GoogleAccountSession]) async -> [String: UIImage] {
        var photos: [String: UIImage] = [:]
        let side = CGSize(width: 28, height: 28)
        for raw in accounts.flatMap(\.profiles).compactMap(\.avatar) where photos[raw] == nil {
            guard let url = URL(string: raw), let image = await ArtworkImageCache.shared.image(for: url, pixels: 84) else { continue }
            photos[raw] = UIGraphicsImageRenderer(size: side).image { _ in
                UIBezierPath(ovalIn: CGRect(origin: .zero, size: side)).addClip()
                image.draw(in: CGRect(origin: .zero, size: side))
            }
        }
        return photos
    }
}

extension View {
    /// Asks before `account` is signed out, naming that login. For the menu and the account page's row.
    func signOutQuestion(_ account: Binding<GoogleAccountSession?>) -> some View {
        modifier(SignOutQuestion(account: account))
    }
}

private struct SignOutQuestion: ViewModifier {
    @Binding var account: GoogleAccountSession?
    @Environment(AppModel.self) private var model

    func body(content: Content) -> some View {
        content.confirmationDialog(
            account.map(ProfileSelectorText.accountHeading) ?? "",
            isPresented: Binding(get: { account != nil }, set: { if !$0 { account = nil } }),
            titleVisibility: .visible,
            presenting: account
        ) { account in
            Button(L10n.signOut, role: .destructive) {
                Task { await model.accounts.removeAccount(account.accountId) }
            }
            Button(L10n.cancel, role: .cancel) {}
        }
    }
}

/// The menu's wording, apart from the view.
enum ProfileSelectorText {
    /// An account's heading: its email, else its name, else "Accounts".
    static func accountHeading(_ account: GoogleAccountSession) -> String {
        if !account.email.trimmingCharacters(in: .whitespaces).isEmpty { return account.email }
        if !account.name.trimmingCharacters(in: .whitespaces).isEmpty { return account.name }
        return L10n.accounts
    }

    /// A profile's second line: its handle, else whether it is the Personal or a Brand profile.
    static func profileSubtitle(_ profile: YouTubeProfile) -> String {
        if !profile.handle.trimmingCharacters(in: .whitespaces).isEmpty { return profile.handle }
        return profile.isBrandAccount ? L10n.brandAccount : L10n.personal
    }
}
