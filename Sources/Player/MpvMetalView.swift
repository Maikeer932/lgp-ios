import QuartzCore
import SwiftUI
import UIKit

/// 基于 CAMetalLayer 的 libmpv 渲染宿主视图（iOS 16+ / MPVKit 1.0.0）。
final class MpvMetalLayerView: UIView {
    override class var layerClass: AnyClass {
        CAMetalLayer.self
    }

    var metalLayer: CAMetalLayer {
        layer as! CAMetalLayer
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        commonInit()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        commonInit()
    }

    private func commonInit() {
        backgroundColor = .black
        isOpaque = true
        let scale = UIScreen.main.scale
        contentScaleFactor = scale
        metalLayer.contentsScale = scale
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.screen.scale ?? UIScreen.main.scale
        contentScaleFactor = scale
        metalLayer.contentsScale = scale
        let drawable = CGSize(
            width: max(1, bounds.width * scale),
            height: max(1, bounds.height * scale)
        )
        if metalLayer.drawableSize != drawable {
            metalLayer.drawableSize = drawable
        }
    }
}

struct MpvVideoViewRepresentable: UIViewRepresentable {
    let onLayerReady: (CAMetalLayer) -> Void

    func makeUIView(context: Context) -> MpvMetalLayerView {
        let view = MpvMetalLayerView(frame: .zero)
        DispatchQueue.main.async {
            onLayerReady(view.metalLayer)
        }
        return view
    }

    func updateUIView(_ uiView: MpvMetalLayerView, context: Context) {}
}
