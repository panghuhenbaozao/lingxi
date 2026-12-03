import SwiftUI

/// 设置页第一行：iOS「设置」风格的账号卡片。
struct AccountSummaryRow: View {
    @EnvironmentObject private var appState: AppState

    private var text: AccountSummaryText {
        AccountSummaryText.make(
            isCloudSignedIn: appState.isCloudAuthenticated,
            isLocalAccount: appState.isLocalOfflineAccount,
            username: appState.cloudConfig.username,
            email: appState.cloudConfig.email,
            lastSyncedAt: appState.cloudConfig.lastSyncedAt
        )
    }

    var body: some View {
        HStack(spacing: 14) {
            UserAvatarView(size: 64)
            VStack(alignment: .leading, spacing: 4) {
                Text(text.title)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(Color(Design.Palette.ink))
                    .lineLimit(1)
                Text(text.subtitle)
                    .font(.footnote)
                    .foregroundStyle(Color(Design.Palette.stone))
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// 键盘、外观、助手、常用四个 Tab 右上角的头像，点按打开账号页。
struct AccountToolbarButton: View {
    @EnvironmentObject private var appState: AppState

    var body: some View {
        Button {
            appState.showAccountSheet = true
        } label: {
            UserAvatarView(size: 32)
                .frame(minWidth: 44, minHeight: 44)
        }
        .accessibilityLabel(appState.isCloudAuthenticated || appState.isLocalOfflineAccount ? "账号与云同步" : "登录灵犀")
    }
}
