import JellyfinSDK
import JellyfinSDKUI
import SwiftUI

/// JellyfinSDK の共通ログイン画面に、このアプリの印と認証後の処理を渡す。
struct LoginView: View {
    @Environment(AuthStore.self) private var auth

    var body: some View {
        JellyfinLoginView(configuration: configuration, provider: auth.authProvider) {
            appIcon
        }
    }

    private var configuration: JellyfinLoginConfiguration {
        JellyfinLoginConfiguration(
            appName: "Musicfin",
            subtitle: String(localized: "音楽ライブラリにサインイン"),
            // SDK の既定色は藍色で、ログイン後の画面の色と食い違うのでアプリのピンクを渡す。
            accentColor: Self.accentColor,
            mode: mode,
            onAuthenticated: { [auth] session in try await auth.signIn(with: session) })
    }

    /// AccentColor はライトの地では WCAG AA の 4.5:1 に届かないので、ライトだけ少し深いピンクにする。
    /// SDK は設定を最初の 1 回しか読まないため、`colorScheme` で選ばず、色の側で外観の切り替えに追従させる。
    nonisolated private static let accentColor = Color(
        uiColor: UIColor { @Sendable traits in
            traits.userInterfaceStyle == .dark
                ? UIColor(named: "AccentColor", in: .main, compatibleWith: traits) ?? .systemPink
                : UIColor(red: 0.78, green: 0.08, blue: 0.24, alpha: 1)
        })

    /// 401 で戻されたときは、理由を示して同じサーバーへの再認証から始める。
    private var mode: JellyfinLoginConfiguration.Mode {
        guard let account = auth.expiredAccount, let message = auth.sessionExpiredMessage else {
            return .standard(initialServerURL: auth.savedServerURL.flatMap(URL.init(string:)))
        }
        return .reauthenticate(
            server: PublicServerInfo(id: account.serverId ?? "", serverName: account.serverName ?? "Jellyfin"),
            serverURL: account.serverURL, username: account.username, expiredMessage: message, locksServer: false)
    }

    @ViewBuilder private var appIcon: some View {
        if let icon = Self.bundleIcon {
            Image(uiImage: icon)
                .resizable()
        } else {
            Image(systemName: "music.note")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.pink)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(.secondarySystemGroupedBackground))
        }
    }

    /// アセットカタログの AppIcon は名前で引けないことがあるので、ビルドが書き出した名前から読む。
    private static var bundleIcon: UIImage? {
        let icons = Bundle.main.object(forInfoDictionaryKey: "CFBundleIcons") as? [String: Any]
        let primary = icons?["CFBundlePrimaryIcon"] as? [String: Any]
        return (primary?["CFBundleIconFiles"] as? [String])?.last.flatMap(UIImage.init(named:))
    }
}

#Preview {
    LoginView()
        .environment(AuthStore())
}
