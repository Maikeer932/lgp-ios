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

    var renderPreset: PlayerRenderPreset = .preset8
    var lockDrawableAfterFirstFrame: Bool = false
    private(set) var layoutCount: Int = 0
    private var lastRoundedBounds: (w: Int, h: Int)? = nil
    var onLayoutStats: ((Int, CGSize, CGSize, CGFloat, CGFloat) -> Void)?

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
        layoutCount += 1
        let scale = window?.screen.scale ?? UIScreen.main.scale
        let nativeScale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        contentScaleFactor = scale
        metalLayer.contentsScale = scale

        switch renderPreset {
        case .preset7:
            // 预设 7：不再手动设置 drawableSize，交给 MoltenVK 自己处理
            break
        case .preset8, .preset10, .preset11:
            // 预设 8/10/11：首帧后锁定微小抖动，但横竖屏切换或大尺寸变化（>40pt）时允许更新 drawableSize 以自适应画面
            let rw = max(1, Int(bounds.width.rounded()))
            let rh = max(1, Int(bounds.height.rounded()))
            let orientationFlipped = lastRoundedBounds.map { ($0.w > $0.h) != (rw > rh) } ?? false
            let majorSizeChanged = lastRoundedBounds.map { abs($0.w - rw) > 40 || abs($0.h - rh) > 40 } ?? true
            if !lockDrawableAfterFirstFrame || orientationFlipped || majorSizeChanged {
                if lastRoundedBounds?.w != rw || lastRoundedBounds?.h != rh {
                    lastRoundedBounds = (rw, rh)
                    let drawable = CGSize(width: CGFloat(rw) * scale, height: CGFloat(rh) * scale)
                    if metalLayer.drawableSize != drawable {
                        metalLayer.drawableSize = drawable
                    }
                }
            }
        default:
            let drawable = CGSize(
                width: max(1, bounds.width * scale),
                height: max(1, bounds.height * scale)
            )
            if metalLayer.drawableSize != drawable {
                metalLayer.drawableSize = drawable
            }
        }

        onLayoutStats?(layoutCount, bounds.size, metalLayer.drawableSize, scale, nativeScale)
    }
}

struct MpvVideoViewRepresentable: UIViewRepresentable {
    var renderPreset: PlayerRenderPreset = .preset8
    var lockDrawableAfterFirstFrame: Bool = false
    var onLayoutStats: ((Int, CGSize, CGSize, CGFloat, CGFloat) -> Void)? = nil
    let onLayerReady: (CAMetalLayer) -> Void

    func makeUIView(context: Context) -> MpvMetalLayerView {
        let view = MpvMetalLayerView(frame: .zero)
        view.renderPreset = renderPreset
        view.lockDrawableAfterFirstFrame = lockDrawableAfterFirstFrame
        view.onLayoutStats = onLayoutStats
        DispatchQueue.main.async {
            onLayerReady(view.metalLayer)
        }
        return view
    }

    func updateUIView(_ uiView: MpvMetalLayerView, context: Context) {
        uiView.renderPreset = renderPreset
        uiView.lockDrawableAfterFirstFrame = lockDrawableAfterFirstFrame
        uiView.onLayoutStats = onLayoutStats
    }
}
