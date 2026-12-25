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
        // 遅れて届く再評価で入力中の文字を壊さないかは `SearchFieldEchoTracker` が決める。
        guard
            context.coordinator.echoes.shouldApply(
                text, fieldText: field.text, hasMarkedText: field.markedTextRange != nil)
        else { return }
        field.text = text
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
        /// 遅れて返ってくる再評価を外からの変更と見分ける。
        var echoes = SearchFieldEchoTracker()

        init(text: Binding<String>) { self.text = text }

        @objc func textChanged(_ field: UISearchTextField) {
            let current = field.text ?? ""
            echoes.recordSent(current)
            text.wrappedValue = current
        }

        /// 検索キーでキーボードを閉じる。閉じないと iPad では結果の下半分が隠れたままになる。
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }

        func textFieldDidEndEditing(_ textField: UITextField) {
            echoes.endEditing()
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
                    // 地は画面と同じ単色で、detail に板のような面は敷かない（仕様 6 章）。`.bar` の material は
                    // 上端に半透明の帯を作り、split view では窓幅いっぱい（板の上まで）広がってしまう。
                    // 透かさず地の色で塞ぐことで、下をくぐる本文も見せない。固定の黒はライトで帯になる。
                    .background(Color(.systemBackground))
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
