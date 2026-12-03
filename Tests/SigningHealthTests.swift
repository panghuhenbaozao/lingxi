import Foundation
import XCTest

final class SigningHealthTests: XCTestCase {
    private func makeMockCMSProvision(
        name: String = "iOS Team Provisioning Profile: com.example.lingxi",
        teamName: String = "Personal Team",
        createdISO: String = "2026-06-01T00:00:00Z",
        expiresISO: String = "2026-06-08T00:00:00Z",
        appGroups: [String] = ["group.other.app", "group.com.lingxi.ime.personal"]
    ) -> Data {
        let groupsXML = appGroups.map { "<string>\($0)</string>" }.joined(separator: "\n")
        let plist = """
        <?xml version="1.0" encoding="UTF-8"?>
        <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
        <plist version="1.0">
        <dict>
            <key>Name</key>
            <string>\(name)</string>
            <key>TeamName</key>
            <string>\(teamName)</string>
            <key>CreationDate</key>
            <date>\(createdISO)</date>
            <key>ExpirationDate</key>
            <date>\(expiresISO)</date>
            <key>Entitlements</key>
            <dict>
                <key>com.apple.security.application-groups</key>
                <array>
                    \(groupsXML)
                </array>
            </dict>
        </dict>
        </plist>
        """
        var blob = Data([0x30, 0x82, 0x05, 0x01, 0x06, 0x09, 0x2A, 0x86])
        blob.append(Data(plist.utf8))
        blob.append(Data([0xA0, 0x82, 0x01, 0xFF, 0x00, 0xDE, 0xAD]))
        return blob
    }

    private func isoDate(_ value: String) -> Date {
        let fmt = ISO8601DateFormatter()
        return fmt.date(from: value)!
    }

    func testParseProvisioningProfileExtractsDatesTeamAndSortedGroups() {
        let cms = makeMockCMSProvision()
        let info = AppGroup.parseProvisioningProfile(from: cms)
        XCTAssertNotNil(info)
        XCTAssertEqual(info?.profileName, "iOS Team Provisioning Profile: com.example.lingxi")
        XCTAssertEqual(info?.teamName, "Personal Team")
        XCTAssertEqual(info?.appGroups.first, "group.com.lingxi.ime.personal")
        XCTAssertEqual(AppGroup.parseAppGroupsFromMobileProvisionData(cms), info?.appGroups)
        XCTAssertEqual(info?.isLikelyFreePersonalSigning, true)
        XCTAssertEqual(info?.creationDate, isoDate("2026-06-01T00:00:00Z"))
        XCTAssertEqual(info?.expirationDate, isoDate("2026-06-08T00:00:00Z"))
    }

    func testHealthLevelTransitionsAndCountdownFormatting() {
        let info = AppGroup.parseProvisioningProfile(from: makeMockCMSProvision())!

        // 剩 5 天 -> healthy
        let day2 = isoDate("2026-06-03T00:00:00Z")
        XCTAssertEqual(info.healthLevel(from: day2), .healthy)
        XCTAssertEqual(info.remainingDays(from: day2), 5)
        XCTAssertTrue(info.remainingSummary(from: day2).contains("5 天"))

        // 剩 18 小时 -> expiringSoon
        let lastDay = isoDate("2026-06-07T06:00:00Z")
        XCTAssertEqual(info.healthLevel(from: lastDay), .expiringSoon)
        XCTAssertEqual(info.remainingDays(from: lastDay), 0)
        XCTAssertEqual(info.remainingHours(from: lastDay), 18)
        XCTAssertTrue(info.remainingSummary(from: lastDay).contains("18 小时"))

        // 到期后 -> expired
        let expired = isoDate("2026-06-08T01:00:00Z")
        XCTAssertEqual(info.healthLevel(from: expired), .expired)
        XCTAssertEqual(info.remainingDays(from: expired), 0)
        XCTAssertTrue(info.remainingSummary(from: expired).contains("已过期"))
    }

    func testOneYearDeveloperProfileIsNotFlaggedAsFreePersonalSigning() {
        let cms = makeMockCMSProvision(
            createdISO: "2026-01-01T00:00:00Z",
            expiresISO: "2027-01-01T00:00:00Z"
        )
        let info = AppGroup.parseProvisioningProfile(from: cms)
        XCTAssertNotNil(info)
        XCTAssertEqual(info?.isLikelyFreePersonalSigning, false)
        XCTAssertEqual(info?.healthLevel(from: isoDate("2026-06-01T00:00:00Z")), .healthy)
    }

    func testMalformedMobileProvisionReturnsNilGracefully() {
        XCTAssertNil(AppGroup.parseProvisioningProfile(from: Data("not a plist".utf8)))
        XCTAssertNil(AppGroup.parseProvisioningProfile(from: Data("<?xml version=\"1.0\"?><plist>broken</plist>".utf8)))

        let unknown = ProvisioningProfileInfo(appGroups: [], profileName: nil, teamName: nil, creationDate: nil, expirationDate: nil)
        XCTAssertEqual(unknown.healthLevel(), .unknown)
        XCTAssertNil(unknown.remainingDays())
        XCTAssertFalse(unknown.isLikelyFreePersonalSigning)
    }
}
