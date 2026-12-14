import QuartzCore
import SwiftUI
import UIKit

/// 对齐 MPVKit 官方 MetalLayer.swift：
/// 1. 拦截 MoltenVK 偶发把 drawableSize 置为 1×1 导致的闪烁；
/// 2. 确保 wantsExtendedDynamicRangeContent 在主线程更新。
final class LgMetalLayer: CAMetalLayer {
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if Int(newValue.width) > 1 && Int(newValue.height) > 1 {
                super.drawableSize = newValue
            }
        }
    }

    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread {
                super.wantsExtendedDynamicRangeContent = newValue
            } else {
                DispatchQueue.main.sync {
                    super.wantsExtendedDynamicRangeContent = newValue
                }
            }
        }
    }
}

/// 基于子图层 LgMetalLayer 的 libmpv 渲染宿主视图（1:1 对齐 MPVKit 官方 MPVMetalViewController）：
/// 由 UIView.layer.addSublayer(metalLayer) 承载，在 layoutSubviews 中无隐式动画地同步 metalLayer.frame = bounds，
/// 把 drawableSize 交由 MoltenVK 随 bounds 自动更新并触发 VK_ERROR_OUT_OF_DATE_KHR，
/// 彻底解决横竖屏切换后 mpv 画面停留在旧横屏尺寸/偏移的问题。
final class MpvMetalLayerView: UIView {
    let metalLayer = LgMetalLayer()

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
        let scale = UIScreen.main.nativeScale
        contentScaleFactor = scale
        metalLayer.contentsScale = scale
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        metalLayer.frame = bounds
        layer.addSublayer(metalLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutCount += 1
        let scale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        let logicalScale = window?.screen.scale ?? UIScreen.main.scale
        contentScaleFactor = scale

        let rw = max(1, Int(bounds.width.rounded()))
        let rh = max(1, Int(bounds.height.rounded()))
        let sizeChanged = (lastRoundedBounds?.w != rw || lastRoundedBounds?.h != rh)
        let orientationFlipped = lastRoundedBounds.map { ($0.w > $0.h) != (rw > rh) } ?? false

        if sizeChanged {
            lastRoundedBounds = (rw, rh)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            metalLayer.contentsScale = scale
            metalLayer.frame = bounds
            CATransaction.commit()

            if orientationFlipped {
                // 旋转动画结束后再兜底同步一次最终 frame，让 MoltenVK 以最终竖屏/横屏尺寸重建 swapchain
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                    guard let self else { return }
                    let finalScale = self.window?.screen.nativeScale ?? UIScreen.main.nativeScale
                    CATransaction.begin()
                    CATransaction.setDisableActions(true)
                    self.metalLayer.contentsScale = finalScale
                    self.metalLayer.frame = self.bounds
                    CATransaction.commit()
                }
            }
        }

        onLayoutStats?(layoutCount, bounds.size, metalLayer.drawableSize, logicalScale, scale)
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
