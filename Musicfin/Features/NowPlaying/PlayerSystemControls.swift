import AVKit
import MediaPlayer
import SwiftUI
import UIKit

/// スライダーを枠の上下中央へ置き直すためだけの `MPVolumeView`。
/// 素の `MPVolumeView` は出力先ボタンが同居していた頃の配置を引きずっていて、
/// 与えた高さの中でスライダーを上寄りに置く。44 pt の枠に入れると左右の記号と中心がずれる。
final class CenteredVolumeView: MPVolumeView {
    override func volumeSliderRect(forBounds bounds: CGRect) -> CGRect {
        let rect = super.volumeSliderRect(forBounds: bounds)
        // 大きさと x は Apple の計算のまま使う。つまみを消して 6 pt の線へ差し替えた分の寸法も
        // あちらが持っているので、こちらで高さを決め直すとその調整まで失う。動かすのは y だけ。
        return CGRect(x: rect.minX, y: bounds.midY - rect.height / 2, width: rect.width, height: rect.height)
    }
}

struct SystemVolumeView: UIViewRepresentable {
    func makeUIView(context: Context) -> CenteredVolumeView {
        // iOS 13 以降の MPVolumeView はスライダーだけで、出力先は下部の AVRoutePickerView が担う。
        // `showsRouteButton` は同時に非推奨となり既定で false なので、明示的に触らない。
        let view = CenteredVolumeView()
        view.isHidden = false
        view.alpha = 1
        // 地は外観の設定に関係なく暗い。SwiftUI の環境は UIKit の部品まで届かないので、ここでも固定する。
        view.overrideUserInterfaceStyle = .dark
        configureSlider(in: view)
        return view
    }

    func updateUIView(_ uiView: CenteredVolumeView, context: Context) {
        uiView.isHidden = false
        uiView.alpha = 1
        configureSlider(in: uiView)
    }

    private func configureSlider(in view: MPVolumeView) {
        guard let slider = view.subviews.compactMap({ $0 as? UISlider }).first else { return }
        // シークバーと同じ 7 pt の線へ揃え、音量だけ UIKit 標準の細線に戻らないよう画像で固定する。
        // 外観で変わる色を使うと、画像へ焼いた時点の外観で固まり、ライトでは暗い地に黒い線が残る。
        slider.setMinimumTrackImage(trackImage(color: .white.withAlphaComponent(0.92)), for: .normal)
        slider.setMaximumTrackImage(trackImage(color: .white.withAlphaComponent(0.28)), for: .normal)
        slider.setThumbImage(UIImage(), for: .normal)
        slider.setThumbImage(UIImage(), for: .highlighted)
    }

    private func trackImage(color: UIColor) -> UIImage {
        // 太さ 7 pt に対して幅を 1 pt 広く取る。半径 3.5 の丸めが左右それぞれ 3.5 pt を使い切るので、
        // 幅 8 なら中央の 1 pt がちょうど直線部になり、そこだけが伸縮域になる。
        // キャップを半径より小さくして中央を作る手もあるが、伸縮域に弧が入って横へ引き伸ばされる。
        // `MPVolumeView` は Simulator に描かれず目視で確かめられないので、弧を入れない形を選ぶ。
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 8, height: 7))
        return renderer.image { context in
            color.setFill()
            UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: 8, height: 7), cornerRadius: 3.5).fill()
        }.resizableImage(withCapInsets: UIEdgeInsets(top: 3.5, left: 3.5, bottom: 3.5, right: 3.5))
    }
}

struct AudioRouteView: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.prioritizesVideoDevices = false
        view.overrideUserInterfaceStyle = .dark
        view.tintColor = .white.withAlphaComponent(0.85)
        view.activeTintColor = .systemPink
        return view
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {}
}
