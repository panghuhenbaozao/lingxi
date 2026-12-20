import Foundation
import XCTest

/// P2-3：权限中心状态映射回归（区分尚未询问 / 已允许 / 部分照片 / 已拒绝 / 受系统限制）。
final class PermissionsCenterStatusTests: XCTestCase {
    func testNotDeterminedOffersInAppRequest() {
        let p = PermissionsCenterStatus.presentation(for: .notDetermined, serviceName: "麦克风")
        XCTAssertEqual(p.statusText, "尚未询问")
        XCTAssertEqual(p.actionTitle, "允许")
        XCTAssertTrue(p.canRequestInApp)
        XCTAssertTrue(PermissionsCenterStatus.shouldRequestInApp(for: .notDetermined))
        XCTAssertTrue(p.accessibilityStatus.contains("尚未询问"))
    }

    func testAuthorizedAndLimitedUseSettingsAction() {
        let authorized = PermissionsCenterStatus.presentation(for: .authorized, serviceName: "语音识别")
        XCTAssertEqual(authorized.statusText, "已允许")
        XCTAssertEqual(authorized.actionTitle, "设置")
        XCTAssertFalse(authorized.canRequestInApp)
        XCTAssertFalse(PermissionsCenterStatus.shouldRequestInApp(for: .authorized))

        let limited = PermissionsCenterStatus.presentation(for: .limited, serviceName: "照片")
        XCTAssertEqual(limited.statusText, "部分照片")
        XCTAssertEqual(limited.actionTitle, "管理")
        XCTAssertFalse(limited.canRequestInApp)
    }

    func testDeniedAndRestrictedAreDistinctAndRequireSystemSettings() {
        let denied = PermissionsCenterStatus.presentation(for: .denied, serviceName: "位置")
        let restricted = PermissionsCenterStatus.presentation(for: .restricted, serviceName: "位置")
        XCTAssertEqual(denied.statusText, "已拒绝")
        XCTAssertEqual(restricted.statusText, "受系统限制")
        XCTAssertNotEqual(denied.statusText, restricted.statusText)
        XCTAssertEqual(denied.actionTitle, "去设置")
        XCTAssertEqual(restricted.actionTitle, "去设置")
        XCTAssertFalse(denied.canRequestInApp)
        XCTAssertFalse(restricted.canRequestInApp)
        XCTAssertTrue(denied.accessibilityStatus.contains("系统设置"))
        XCTAssertTrue(restricted.accessibilityStatus.contains("系统限制"))
    }

    func testAllStatesProduceNonEmptyLabels() {
        let states: [PermissionAccessState] = [.notDetermined, .authorized, .limited, .denied, .restricted]
        for state in states {
            let p = PermissionsCenterStatus.presentation(for: state, serviceName: "照片")
            XCTAssertFalse(p.statusText.isEmpty)
            XCTAssertFalse(p.actionTitle.isEmpty)
            XCTAssertFalse(p.accessibilityStatus.isEmpty)
        }
    }
}
