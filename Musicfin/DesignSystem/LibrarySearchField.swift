import SwiftUI
import UIKit

// MARK: - 検索欄とナビゲーションバーの余白

/// iPad の drawer は split detail の端まで広がり、navigation bar の余白も継がない。
/// 正確な detail 余白を保つ必要があるため、iPad だけ検索欄を自前で配置する。
private struct LibrarySearchField: UIViewRepresentable {
    @Binding var text: String
    let prompt: String

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UISearchTextField {
        let field = UISearchTextField()
        field.placeholder = prompt
        field.returnKeyType = .search
        field.delegate = context.coordinator
        field.clearButtonMode = .whileEditing
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.addTarget(
            context.coordinator,
            action: #selector(Coordinator.textChanged(_:)),
            for: .editingChanged
        )
        return field
    }

    func updateUIView(_ field: UISearchTextField, context: Context) {
        context.coordinator.text = $text
        field.placeholder = prompt
        // 変換途中の文字を SwiftUI の再評価で壊さない。
        guard field.markedTextRange == nil, field.text != text else { return }
        // 再評価は入力より遅れて届くので、この欄が自分で送った値が古いまま返ってくる。
        // 速く打つと「Ray」が「R」に戻るのはこれ。ただし編集中を丸ごと除くと、sidebar の
        // 検索を選び直したときの `searchQuery = ""` まで届かなくなる。そこで「自分が送った値」
        // だけを無視し、外から来た値は編集中でも反映する。
        // 送った順に消すのは、編集中に一度空にした履歴が残ったままだと、
        // 後から来た外部の空文字まで自分の echo と見なして無視してしまうため。
        if let echo = context.coordinator.sentTexts.firstIndex(of: text) {
            context.coordinator.sentTexts.removeFirst(echo + 1)
            return
        }
        field.text = text
        context.coordinator.sentTexts.removeAll()
    }

    func sizeThatFits(
        _ proposal: ProposedViewSize,
        uiView: UISearchTextField,
        context: Context
    ) -> CGSize? {
        CGSize(
            width: proposal.width ?? uiView.intrinsicContentSize.width,
            height: uiView.intrinsicContentSize.height
        )
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>
        /// この欄が binding へ送った値を送った順に憶える。遅れて返ってくる再評価を外からの変更と見分ける。
        var sentTexts: [String] = []

        init(text: Binding<String>) { self.text = text }

        @objc func textChanged(_ field: UISearchTextField) {
            let current = field.text ?? ""
            sentTexts.append(current)
            text.wrappedValue = current
        }

        /// 検索キーでキーボードを閉じる。閉じないと iPad では結果の下半分が隠れたままになる。
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }

        /// 編集を抜けたら憶えた値を捨てる。次の編集まで持ち越すと、外からの変更を取りこぼす。
        func textFieldDidEndEditing(_ textField: UITextField) {
            sentTexts.removeAll()
        }
    }
}

extension View {
    /// iPhone は標準 drawer、iPad は detail 本文と同じ 34.5 pt に検索欄そのものを揃える。
    @ViewBuilder
    func librarySearchable(
        text: Binding<String>,
        prompt: LocalizedStringResource,
        horizontalMargin: CGFloat,
        isEnabled: Bool = true
    ) -> some View {
        if !isEnabled {
            self
        } else if UIDevice.current.userInterfaceIdiom == .pad {
            safeAreaInset(edge: .top, spacing: 0) {
                LibrarySearchField(text: text, prompt: String(localized: prompt))
                    .padding(.horizontal, horizontalMargin)
                    .padding(.top, 8)
                    .padding(.bottom, 12)
                    // 地は黒一色で、detail に板のような面は敷かない（仕様 6 章）。`.bar` の material は
                    // 上端に半透明の帯を作り、split view では窓幅いっぱい（板の上まで）広がってしまう。
                    // 透かさず黒で塞ぐことで、下をくぐる本文も見せない。
                    .background(Color.black)
            }
        } else {
            searchable(
                text: text,
                placement: .navigationBarDrawer(displayMode: .always),
                prompt: Text(prompt)
            )
        }
    }
}
