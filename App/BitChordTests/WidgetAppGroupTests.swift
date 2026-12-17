import XCTest
@testable import BitChord

/// The widget reads what the app writes only through the App Group this install was signed with,
/// which a sideloader renames. Asking for the declared name left the widget on "Nothing played yet".
final class WidgetAppGroupTests: XCTestCase {
    func testTheGroupAReSignerRenamedIsTheOneUsed() {
        XCTAssertEqual(SharedConstants.resolveAppGroup(signed: ["group.com.music.bitchord.ABCDE12345"], altStore: nil),
                       "group.com.music.bitchord.ABCDE12345")
        XCTAssertEqual(SharedConstants.resolveAppGroup(signed: nil, altStore: ["group.com.music.bitchord.ABCDE12345"]),
                       "group.com.music.bitchord.ABCDE12345")
    }

    func testAProfilesOnlyGroupIsUsedHoweverItWasRenamed() {
        XCTAssertEqual(SharedConstants.resolveAppGroup(signed: ["group.ABCDE12345.com.music.bitchord"], altStore: nil),
                       "group.ABCDE12345.com.music.bitchord")
    }

    func testAnotherAppsGroupOrNoneFallsBackToTheDeclaredOne() {
        XCTAssertEqual(SharedConstants.resolveAppGroup(signed: ["group.com.music.bitchordx", "group.other"], altStore: nil),
                       SharedConstants.declaredAppGroup)
        XCTAssertEqual(SharedConstants.resolveAppGroup(signed: nil, altStore: nil), SharedConstants.declaredAppGroup)
    }

    func testTheGroupsAreReadOutOfTheProfilesSignedEnvelope() throws {
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <plist version="1.0"><dict><key>Entitlements</key><dict>
        <key>com.apple.security.application-groups</key><array><string>group.com.music.bitchord.ABCDE12345</string></array>
        </dict></dict></plist>
        """
        // The XML sits between binary CMS bytes in a real profile.
        var data = Data([0x30, 0x82, 0x2a, 0x00, 0xff])
        data.append(Data(plist.utf8))
        data.append(Data([0x00, 0xa0, 0x82]))
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("embedded-\(UUID()).mobileprovision")
        try data.write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        XCTAssertEqual(SharedConstants.provisionedAppGroups(profile: url), ["group.com.music.bitchord.ABCDE12345"])
        XCTAssertNil(SharedConstants.provisionedAppGroups(profile: nil))
    }
}
