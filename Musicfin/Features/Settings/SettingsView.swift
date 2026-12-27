import SwiftUI

/// Jellyfin のアカウント情報・音質・ログアウトをまとめた画面。`sheet` で表示する前提。
struct AccountView: View {
    @Environment(AuthStore.self) private var auth
    @Environment(PlaybackSettings.self) private var settings
    @Environment(\.dismiss) private var dismiss
    #if DEBUG
    /// フルプレイヤーの開き方。**実機比較のための一時的な切り替え**なので、再生の設定とは器を分ける。
    @AppStorage(PlayerPresentationStyle.storageKey) private var playerStyle = PlayerPresentationStyle.slideUp
    @AppStorage(LyricsScrollAnimation.storageKey) private var lyricsAnimation = LyricsScrollAnimation.easeInOut
    #endif
    @State private var confirmsSignOut = false
    @State private var showsLicenses = false

    private var userName: String {
        if case .signedIn(let user) = auth.state, !user.isEmpty { return user }
        return String(localized: "ユーザー")
    }

    var body: some View {
        @Bindable var settings = settings

        VStack(spacing: 0) {
            header
                .padding(.horizontal, 16)
                .padding(.top, 16)

            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    accountSurface
                    qualitySurface(wifi: $settings.wifiQuality, cellular: $settings.cellularQuality)
                    #if DEBUG
                    playerSurface
                    #endif
                    aboutSurface
                    signOutSurface
                }
                .padding(.horizontal, 16)
                // ヘッダーは固定されているので、最初のカードは節どうしの間隔より詰めて続ける。
                .padding(.top, 20)
                .padding(.bottom, 40)
            }
        }
        .background(Color(.systemBackground).ignoresSafeArea())
        .confirmationDialog("ログアウトしますか？", isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button("ログアウト", role: .destructive) {
                // サインアウトするとルートが切り替わるため、残った sheet がログイン画面を覆わないよう先に閉じる。
                dismiss()
                auth.signOut()
            }
        } message: {
            Text("\(userName) としてのセッションを終了します。")
        }
        .sheet(isPresented: $showsLicenses) { LicensesView() }
        .presentationDragIndicator(.visible)
        .sensoryFeedback(.selection, trigger: settings.wifiQuality)
        .sensoryFeedback(.selection, trigger: settings.cellularQuality)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "play.square.stack")
                .font(.title2)
                .foregroundStyle(.tint)
            // 見出しは本文より一段だけ太く大きい程度に留める（Apple 実機の実測 17 pt）。
            Text("Jellyfin Account")
                .font(.headline)
            Spacer()
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.title3.weight(.semibold))
                    .frame(width: 44, height: 44)
                    .background(Color(.secondarySystemBackground), in: .circle)
            }
            .buttonStyle(.plain)
            // iPad のハードウェアキーボードでは Escape で閉じられるようにする。
            .keyboardShortcut(.cancelAction)
            .accessibilityLabel("閉じる")
        }
    }

    private var accountSurface: some View {
        VStack(alignment: .leading, spacing: 0) {
            // 円と名前の間は 8 pt（Apple 実機の実測）。他の利用箇所には及ぼさないので呼び出し側で指定する。
            HStack(spacing: 8) {
                AccountAvatar(name: userName, size: 56)
                VStack(alignment: .leading, spacing: 4) {
                    // 名前は節の見出しではないので太らせない（Apple 実機の実測も 17 pt・regular で、
                    // 一覧の行の文字と同じ太さ）。太らせると「音質」などの見出しと同じ重さに見えてしまう。
                    Text(userName).font(.body)
                    Text(auth.serverName ?? "Jellyfin")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }
            .padding(16)

            Divider().padding(.horizontal, 16)

            VStack(alignment: .leading, spacing: 4) {
                Text("サーバー URL")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Text(auth.client?.serverURL.absoluteString ?? "—")
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
            .padding(16)
        }
        .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
    }

    private func qualitySurface(wifi: Binding<StreamQuality>, cellular: Binding<StreamQuality>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("音質").font(.title3.bold())
            VStack(spacing: 0) {
                QualityPicker(title: "Wi-Fi", systemImage: "wifi", selection: wifi)
                    .accessibilityIdentifier("account.quality.wifi")
                    .padding(16)
                Divider().padding(.horizontal, 16)
                QualityPicker(
                    title: "モバイル通信",
                    systemImage: "antenna.radiowaves.left.and.right",
                    selection: cellular
                )
                .padding(16)
            }
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
            Text("ロスレスは通信量が大きく、変更は次の曲から反映されます。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                // カード内の行と左端を揃え、説明だけ外側へ張り付かないようにする。
                .padding(.horizontal, 16)
        }
    }

    #if DEBUG
    /// プレイヤーの開き方と歌詞の行送り。**実機で見比べるための節**で、採る方式が決まったら消す
    /// （仕様 4.1.1 章・5.2 章）。カードの形は音質の節と同じにして、並んだときに別物に見えないようにする。
    private var playerSurface: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("プレイヤー").font(.title3.bold())
            VStack(spacing: 16) {
                PlayerStylePicker(selection: $playerStyle)
                    .accessibilityIdentifier("account.player-style")
                Divider()
                LyricsAnimationPicker(selection: $lyricsAnimation)
            }
            .padding(16)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
            Text("実機比較用の一時的な切り替えです。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                // カード内の行と左端を揃え、説明だけ外側へ張り付かないようにする。
                .padding(.horizontal, 16)
        }
    }
    #endif

    private var aboutSurface: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("このアプリについて").font(.title3.bold())
            VStack(spacing: 0) {
                Link(destination: AppLinks.privacyPolicy) {
                    aboutRow("プライバシーポリシー", systemImage: "hand.raised", accessory: "arrow.up.right")
                }
                .accessibilityIdentifier("account.privacy-policy")
                Divider().padding(.horizontal, 16)
                Link(destination: AppLinks.support) {
                    aboutRow("サポート", systemImage: "questionmark.circle", accessory: "arrow.up.right")
                }
                .accessibilityIdentifier("account.support")
                Divider().padding(.horizontal, 16)
                Button {
                    showsLicenses = true
                } label: {
                    aboutRow("オープンソースライセンス", systemImage: "doc.text", accessory: "chevron.right")
                }
                .accessibilityIdentifier("account.licenses")
                Divider().padding(.horizontal, 16)
                HStack {
                    Text("バージョン")
                    Spacer()
                    Text(AppLinks.version)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
                .padding(16)
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("account.version")
            }
            .buttonStyle(.plain)
            .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
        }
    }

    private func aboutRow(_ title: LocalizedStringKey, systemImage: String, accessory: String) -> some View {
        HStack(spacing: 12) {
            Image(systemName: systemImage).foregroundStyle(.tint).frame(width: 24)
            Text(title)
            Spacer()
            Image(systemName: accessory).font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(16)
        .contentShape(.rect)
    }

    private var signOutSurface: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button("ログアウト", role: .destructive) { confirmsSignOut = true }
                .frame(maxWidth: .infinity, minHeight: 52)
                .background(Color(.secondarySystemBackground), in: .rect(cornerRadius: 18))
                // 確認ダイアログにも同じ文言のボタンが出るので、入口の側を区別する。
                .accessibilityIdentifier("account.sign-out")
            Text("ログアウトしてもサーバーの URL は保持されます。")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 16)
        }
    }
}

private struct QualityPicker: View {
    let title: LocalizedStringResource
    let systemImage: String
    @Binding var selection: StreamQuality

    var body: some View {
        Menu {
            Picker(title, selection: $selection) {
                ForEach(StreamQuality.allCases) { quality in
                    Text(quality.title).tag(quality)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: systemImage).foregroundStyle(.tint).frame(width: 24)
                Text(title)
                Spacer()
                Text(selection.title).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(selection.title)
    }
}

private enum AppLinks {
    static let privacyPolicy = URL(string: "https://github.com/qtmleap/Musicfin/blob/master/PRIVACY.md")!
    static let support = URL(string: "https://github.com/qtmleap/Musicfin/issues")!

    /// 問い合わせで版を特定できるように、ビルド番号まで並べる。
    static var version: String {
        let info = Bundle.main.infoDictionary
        let short = info?["CFBundleShortVersionString"] as? String ?? "—"
        let build = info?["CFBundleVersion"] as? String ?? "—"
        return "\(short) (\(build))"
    }
}

#if DEBUG
/// 行送りの動き方の 4 択。行の形は `PlayerStylePicker` に合わせる（同じ画面に並ぶので形を変えない）。
private struct LyricsAnimationPicker: View {
    @Binding var selection: LyricsScrollAnimation

    var body: some View {
        Menu {
            Picker("歌詞の行送り", selection: $selection) {
                ForEach(LyricsScrollAnimation.allCases) { animation in
                    Text(animation.title).tag(animation)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "quote.bubble").foregroundStyle(.tint).frame(width: 24)
                Text("歌詞の行送り")
                Spacer()
                Text(selection.title).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(selection.title)
    }
}

/// 開き方の 2 択。行の形は `QualityPicker` に合わせる（同じ画面に並ぶので形を変えない）。
private struct PlayerStylePicker: View {
    @Binding var selection: PlayerPresentationStyle

    var body: some View {
        Menu {
            Picker("開き方", selection: $selection) {
                ForEach(PlayerPresentationStyle.allCases) { style in
                    Text(style.title).tag(style)
                }
            }
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "rectangle.expand.vertical").foregroundStyle(.tint).frame(width: 24)
                Text("開き方")
                Spacer()
                Text(selection.title).foregroundStyle(.secondary)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityValue(selection.title)
    }
}

#endif

/// 配布物に組み込んでいる依存の著作権表示。増やすのは依存を足したときだけなので、手で持つ。
/// 足し忘れは `LocalizationParityTests` が解決結果との突き合わせで見つける。
private struct LicensesView: View {
    @Environment(\.dismiss) private var dismiss

    private static let packages: [(name: String, copyright: String)] = [
        ("Alamofire", "Copyright (c) 2014-2022 Alamofire Software Foundation"),
        ("JellyfinSDK", "Copyright (c) 2026 qtmleap"),
        ("QuantumLeap (QuantumLeapUpdates, QuantumLeapKeychain)", "Copyright (c) 2025 QuantumLeap"),
        ("Siren", "Copyright (c) 2015 Arthur Ariel Sabintsev"),
        ("swift-clocks", "Copyright (c) 2022 Point-Free"),
        ("swift-concurrency-extras", "Copyright (c) 2023 Point-Free"),
        ("swift-issue-reporting", "Copyright (c) 2021 Point-Free, Inc."),
    ]

    var body: some View {
        NavigationStack {
            List(Self.packages, id: \.name) { package in
                NavigationLink(package.name) {
                    ScrollView {
                        // `JellyfinSDK` は配布元にライセンス文書が無いので、許諾条件は書かず著作権表示だけを出す。
                        Text(
                            verbatim: package.name == "JellyfinSDK"
                                ? package.copyright : "MIT License\n\n\(package.copyright)\n\n\(Self.mitTerms)"
                        )
                        .font(.footnote)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding()
                    }
                    .navigationTitle(package.name)
                    .navigationBarTitleDisplayMode(.inline)
                }
            }
            .navigationTitle("オープンソースライセンス")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    // 配置は確定側でも、Escape で閉じられないと iPad のキーボードから抜けられない。
                    Button("閉じる") { dismiss() }
                        .keyboardShortcut(.cancelAction)
                }
            }
        }
    }

    /// MIT の依存は本文が同じなので、共有して著作権表示だけを差し替える。
    private static let mitTerms = """
        Permission is hereby granted, free of charge, to any person obtaining a copy of this software and \
        associated documentation files (the "Software"), to deal in the Software without restriction, including \
        without limitation the rights to use, copy, modify, merge, publish, distribute, sublicense, and/or sell \
        copies of the Software, and to permit persons to whom the Software is furnished to do so, subject to the \
        following conditions:

        The above copyright notice and this permission notice shall be included in all copies or substantial \
        portions of the Software.

        THE SOFTWARE IS PROVIDED "AS IS", WITHOUT WARRANTY OF ANY KIND, EXPRESS OR IMPLIED, INCLUDING BUT NOT \
        LIMITED TO THE WARRANTIES OF MERCHANTABILITY, FITNESS FOR A PARTICULAR PURPOSE AND NONINFRINGEMENT. IN \
        NO EVENT SHALL THE AUTHORS OR COPYRIGHT HOLDERS BE LIABLE FOR ANY CLAIM, DAMAGES OR OTHER LIABILITY, \
        WHETHER IN AN ACTION OF CONTRACT, TORT OR OTHERWISE, ARISING FROM, OUT OF OR IN CONNECTION WITH THE \
        SOFTWARE OR THE USE OR OTHER DEALINGS IN THE SOFTWARE.
        """
}

#Preview {
    AccountView()
        .environment(AuthStore())
        .environment(PlaybackSettings())
}
