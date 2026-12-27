import SwiftUI
import UIKit

extension RootView {
    var padSidebar: some View {
        // 参照の板は bar を持たない。`NavigationStack` を噛ませると窓の safe area ぶんだけ下がり、
        // 板の中で位置が合わなくなるので、上の余白は自分で持つ。
        VStack(spacing: 0) {
            List(selection: $padSelection) {
                padSidebarRow("検索", systemImage: "magnifyingglass", destination: .search)
                padSidebarRow("ホーム", systemImage: "house", destination: .home, accentsIcon: true)
                padSidebarRow("新着", systemImage: "square.grid.2x2", destination: .new)
                padSidebarRow(
                    "ラジオ", systemImage: "dot.radiowaves.left.and.right", destination: .radio,
                    accentsIcon: true)
                Section(isExpanded: $showsLibrarySection) {
                    padSidebarRow(
                        "最近追加した項目", systemImage: "clock", destination: .recentlyAdded,
                        accentsIcon: true)
                    padSidebarRow(
                        "アーティスト", systemImage: "music.mic", destination: .artists,
                        accentsIcon: true)
                    padSidebarRow(
                        "アルバム", systemImage: "square.stack", destination: .albums,
                        accentsIcon: true)
                    padSidebarRow("曲", systemImage: "music.note", destination: .songs, accentsIcon: true)
                    padSidebarRow("ジャンル", systemImage: "guitars", destination: .genres, accentsIcon: true)
                    padSidebarRow(
                        "ダウンロード済み", systemImage: "arrow.down.circle", destination: .downloaded,
                        accentsIcon: true)
                } header: {
                    padSidebarSectionHeader("ライブラリ")
                }
                Section(isExpanded: $showsPlaylistSection) {
                    padSidebarRow(
                        "すべてのプレイリスト", systemImage: "square.grid.3x3",
                        destination: .playlists, accentsIcon: true)
                    padFavoriteSongsSidebarRow
                    ForEach(library.playlists) { playlist in
                        padPlaylistSidebarRow(playlist)
                    }
                } header: {
                    padSidebarSectionHeader("プレイリスト")
                }
            }
            // split view の外では一覧形式が既定に戻り、区分の開閉も行の余白も参照と食い違うので明示する。
            .listStyle(.sidebar)
            // 一覧側の下限を下げないと、行に高さを与えても sidebar 既定の 52 pt まで戻される。
            .environment(\.defaultMinListRowHeight, PadShell.sidebarRowHeight)
            // 区分の前の余白も既定のままだと参照より広い。見出しの位置を実測に合わせる。
            .listSectionSpacing(.custom(8.5))
            // 板の material を見せるため、一覧が持つ地は外す。
            .scrollContentBackground(.hidden)
            // 一覧の既定の上余白は参照より広いので、板の中では自分で詰める。
            .contentMargins(.top, PadShell.sidebarListTopMargin, for: .scrollContent)
            // 基準の account 行は地を持たず、一覧の末尾がぼかし越しに透ける。`safeAreaInset` は
            // 場所を空けるだけで端の効果はそこまで伸びないので、帯として渡して効果の対象にする。
            // 末尾の行が隠れない余白もこれで確保されるため、`contentMargins` は足さない。
            .compatibleBottomBar(
                // 旧 OS で敷く地が板の角からはみ出さないよう、下 2 角を板と同じ半径にする。
                legacyShape: .rect(
                    bottomLeadingRadius: PadShell.sidebarCornerRadius,
                    bottomTrailingRadius: PadShell.sidebarCornerRadius, style: .continuous)
            ) { padSidebarFooter }
            .padding(.top, PadShell.sidebarHeaderHeight)
            .task { await library.loadPlaylists() }
            .onChange(of: library.playlists) { old, new in followSelectedPlaylist(from: old, to: new) }
        }
    }

    /// 行の選択は項目の値そのもので照合するので、名前や曲数が変わったら選択も新しい値へ差し替える。
    /// 消えたプレイリストを選んだままにすると、detail に削除済みの画面が残る。
    private func followSelectedPlaylist(from old: [MediaItem], to new: [MediaItem]) {
        guard case .playlist(let selected) = padSelection else { return }
        if let current = new.first(where: { $0.id == selected.id }) {
            if current != selected { padSelection = .playlist(current) }
        } else if old.contains(where: { $0.id == selected.id }) {
            padSelection = .playlists
        }
    }

    /// 区分の見出し。split view の sidebar 列は見出しの下余白を既定より 1.5 pt 広く取るので、
    /// 参照どおりの行送りに戻すぶんだけ詰める。`Section("…")` の簡易形では触れない。
    private func padSidebarSectionHeader(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .padding(.bottom, -1.5)
            // 余白を詰めた後に下限を設け、標準 Section の開閉領域を 44 pt 以上に保つ。
            .frame(maxWidth: .infinity, minHeight: PadShell.sidebarRowHeight, alignment: .leading)
            .contentShape(Rectangle())
    }

    /// `accentsIcon` は基準画像で記号だけ pink に塗られている行。文字は選ばれるまで白のままなので、
    /// 行ごと色を変えずに記号だけ塗り分ける。検索・新着は基準でも白い。
    private func padSidebarRow(
        _ title: LocalizedStringKey, systemImage: String, destination: PadDestination,
        accentsIcon: Bool = false
    ) -> some View {
        padSidebarRow(destination) {
            Label {
                Text(title)
            } icon: {
                Image(systemName: systemImage)
                    .foregroundStyle(
                        accentsIcon || padSelection == destination
                            ? PadShell.sidebarAccent : Color.primary
                    )
                    // 飾りの記号を残すと、行の名前ではなく記号名が読み上げられる。
                    .accessibilityHidden(true)
            }
        }
    }

    /// 参照の「お気に入りの曲」だけは記号ではなく、作品画像と同じ 28 pt の淡い角丸タイルに
    /// accent の星を載せた枠で出る。記号に置き換えると前後のプレイリスト行と大きさが揃わない。
    private var padFavoriteSongsSidebarRow: some View {
        padSidebarRow(.favorites, usesFixedHeight: false) {
            HStack(spacing: 12) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .fill(PadShell.sidebarTileFill)
                    .frame(width: 28, height: 28)
                    .overlay {
                        Image(systemName: "star.fill")
                            .font(.system(size: 15))
                            .foregroundStyle(PadShell.sidebarAccent)
                            // 他の行と同じく、飾りの星は読み上げない。
                            .accessibilityHidden(true)
                    }
                Text("お気に入りの曲")
                    .lineLimit(1)
            }
        }
    }

    /// プレイリストの行だけは参照どおり作品画像を出す。記号に置き換えるとどの一覧か見分けられない。
    private func padPlaylistSidebarRow(_ playlist: MediaItem) -> some View {
        padSidebarRow(.playlist(playlist), usesFixedHeight: false) {
            HStack(spacing: 12) {
                ArtworkView(item: playlist, size: 28, cornerRadius: 5)
                Text(playlist.displayName)
                    .lineLimit(1)
            }
        }
    }

    /// `usesFixedHeight` は記号と文字だけの行。参照の 44 pt に揃えるため高さを固定する。
    /// 作品画像を出す行は参照でも少し高いので、固定せず中身に任せる。
    private func padSidebarRow<Label: View>(
        _ destination: PadDestination, usesFixedHeight: Bool = true,
        @ViewBuilder label: () -> Label
    ) -> some View {
        // 行は `Button` ではなく `List(selection:)` の選択肢にする。ボタンで `padSelection` を
        // 書くだけでは split view は選択を知らないままで、選択状態の読み上げも列の追従も自分で
        // 作ることになる。選択として渡せば板と detail の対応は SwiftUI 側が持つ。
        label()
            .frame(maxWidth: .infinity, alignment: .leading)
            // 行の高さは自分で決める。既定の上下余白を残すと 52 pt になり、参照の 44 pt に収まらない。
            .frame(
                height: usesFixedHeight
                    ? PadShell.sidebarRowHeight : PadShell.sidebarArtworkRowHeight
            )
            .contentShape(.rect)
            .tag(destination)
            .background { PadSidebarFocusStyle() }
            .listRowInsets(
                EdgeInsets(
                    top: 0, leading: PadShell.sidebarRowInset, bottom: 0,
                    trailing: PadShell.sidebarRowInset)
            )
            // 参照の板に行の区切り線は無い。一覧側へまとめて指定しても行までは届かない。
            .listRowSeparator(.hidden)
            .accessibilityIdentifier("sidebar.\(destination.identifier)")
            .foregroundStyle(padSelection == destination ? PadShell.sidebarAccent : Color.primary)
            // 参照の選択背景は左右に余白を置いた 473×88 px（236.5×44 pt）で、角の半径は高さの半分に一致した。
            // 矩形のまま塗ると選択行だけ角が立つので、行の高さに追従する Capsule で塗る。
            // 左右の余白は sidebar 既定の行 inset が既に実測と 1 px 差で一致するため、ここでは足さない。
            // 選択の地は自分で描くので、`List` の既定の選択色は出させない。
            .listRowBackground(
                Capsule(style: .continuous)
                    .fill(padSelection == destination ? Color(.tertiarySystemFill) : Color.clear)
            )
    }

    /// sidebar 下端に固定するアカウント行。参照では一覧が下を通り抜けるので、押し下げずに重ねる。
    private var padSidebarFooter: some View {
        Button {
            showsAccount = true
        } label: {
            HStack(spacing: 12) {
                AccountAvatar(name: accountName, size: 44)
                Text(accountName ?? String(localized: "ユーザー"))
                    .font(.title3.weight(.semibold))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 20)
            // 中身ではなく高さそのものを決める。アバターや名前が変わっても行の中心を動かさない。
            .frame(height: PadShell.sidebarFooterHeight)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.primary)
        // 基準の account 行は板の下端から 48 pt 上が中心。
        .padding(.bottom, PadShell.sidebarFooterBottomPadding)
        // 端の効果だけでは下を通る行の文字が名前に重なって読めないので、板と同じ面を敷く。
        // 旧 OS は `compatibleBottomBar` が地を敷くため、重ねない。
        .background {
            if #available(iOS 26, *) {
                PadSidebarSurface(
                    shape: .rect(
                        bottomLeadingRadius: PadShell.sidebarCornerRadius,
                        bottomTrailingRadius: PadShell.sidebarCornerRadius, style: .continuous)
                )
            }
        }
        .accessibilityIdentifier("sidebar.account")
        // Home の右上のアバターは iPad では出さないので、この行がアカウントの入口を名乗る。
        .accessibilityLabel("アカウント")
        .accessibilityValue(accountName ?? String(localized: "ユーザー"))
    }

    private var accountName: String? {
        if case .signedIn(let user) = auth.state, !user.isEmpty { return user }
        return nil
    }
}
