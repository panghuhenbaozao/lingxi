import Foundation

/// P2-3：权限中心纯状态映射（不依赖 UIKit / 系统权限框架，便于在单元测试中覆盖所有状态）。
enum PermissionAccessState: Equatable {
    case notDetermined
    case authorized
    case limited
    case denied
    case restricted
}

struct PermissionStatusPresentation: Equatable {
    let statusText: String
    let actionTitle: String
    /// 仅在“尚未询问”时由 App 内触发系统授权弹窗；其余状态只能引导用户前往系统设置。
    let canRequestInApp: Bool
    let accessibilityStatus: String
}

enum PermissionsCenterStatus {
    static func presentation(for state: PermissionAccessState, serviceName: String = "") -> PermissionStatusPresentation {
        let name = serviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let prefix = name.isEmpty ? "" : "\(name)"
        switch state {
        case .notDetermined:
            return PermissionStatusPresentation(
                statusText: "尚未询问",
                actionTitle: "允许",
                canRequestInApp: true,
                accessibilityStatus: "\(prefix)尚未询问，点按允许后由系统弹窗确认"
            )
        case .authorized:
            return PermissionStatusPresentation(
                statusText: "已允许",
                actionTitle: "设置",
                canRequestInApp: false,
                accessibilityStatus: "\(prefix)已允许"
            )
        case .limited:
            return PermissionStatusPresentation(
                statusText: "部分照片",
                actionTitle: "管理",
                canRequestInApp: false,
                accessibilityStatus: "\(prefix)为部分允许，可在系统设置中调整"
            )
        case .denied:
            return PermissionStatusPresentation(
                statusText: "已拒绝",
                actionTitle: "去设置",
                canRequestInApp: false,
                accessibilityStatus: "\(prefix)已拒绝，需要前往系统设置开启"
            )
        case .restricted:
            return PermissionStatusPresentation(
                statusText: "受系统限制",
                actionTitle: "去设置",
                canRequestInApp: false,
                accessibilityStatus: "\(prefix)受系统限制，无法在 App 内更改"
            )
        }
    }

    /// 统一按钮点击路由：尚未询问走系统授权请求，其余状态一律打开系统设置。
    static func shouldRequestInApp(for state: PermissionAccessState) -> Bool {
        presentation(for: state).canRequestInApp
    }
}
