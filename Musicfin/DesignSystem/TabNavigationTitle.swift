import SwiftUI
import UIKit

private struct TabNavigationTitle: ViewModifier {
    let title: Text

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                // 小さいタイトルへ切り替えずに退場させるため、compact 側だけ空にする。
                ToolbarItem(placement: .title) {
                    Color.clear
                        .frame(width: 0, height: 0)
                        .accessibilityHidden(true)
                }
            }
            .libraryNavigationMargins(UIDevice.current.userInterfaceIdiom == .pad ? 34.5 : 20)
    }
}

/// ライブラリから開く子画面の画面名。iPad の板の行き先は押し込みではなく入口なので、
/// `.large` だと中央の小さな題名に落ちる。iPhone は押し込み画面の畳み方を変えない。
private struct LibraryChildNavigationTitle: ViewModifier {
    let title: Text

    func body(content: Content) -> some View {
        if UIDevice.current.userInterfaceIdiom == .pad {
            content
                .navigationTitle(title)
                .toolbarTitleDisplayMode(.inlineLarge)
                .libraryNavigationMargins(34.5)
        } else {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.large)
                .libraryNavigationMargins(20)
        }
    }
}

extension View {
    func libraryChildNavigationTitle(_ title: Text) -> some View {
        modifier(LibraryChildNavigationTitle(title: title))
    }

    @ViewBuilder
    func tabNavigationTitle(_ title: Text, isEnabled: Bool = true) -> some View {
        if isEnabled {
            modifier(TabNavigationTitle(title: title))
        } else {
            self
        }
    }
}
