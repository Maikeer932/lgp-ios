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

/// 基于子图层 LgMetalLayer 的 libmpv 渲染宿主视图：
/// 旋转落定后无隐式动画同步 frame + drawableSize，并通知 mpv 重建 VO，
/// 彻底解决横屏片切回变形及竖屏片旋转错位问题。
final class MpvMetalLayerView: UIView {
    let metalLayer = LgMetalLayer()

    var renderPreset: PlayerRenderPreset = .preset8
    var lockDrawableAfterFirstFrame: Bool = false
    private(set) var layoutCount: Int = 0
    private var lastRoundedBounds: (w: Int, h: Int)? = nil
    private var settleWorkItem: DispatchWorkItem? = nil
    var onLayoutStats: ((Int, CGSize, CGSize, CGFloat, CGFloat) -> Void)?
    var onOrientationLayoutSettled: (() -> Void)?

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
        metalLayer.contentsGravity = .resizeAspect
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        metalLayer.frame = bounds
        layer.addSublayer(metalLayer)
    }

    private func syncMetalLayerGeometry(forceDrawable: Bool) {
        let rw = max(1, Int(bounds.width.rounded()))
        let rh = max(1, Int(bounds.height.rounded()))
        guard rw > 1, rh > 1 else { return }
        let scale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        contentScaleFactor = scale

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.contentsScale = scale
        if metalLayer.frame != bounds {
            metalLayer.frame = bounds
        }
        if forceDrawable {
            let targetDrawable = CGSize(width: CGFloat(rw) * scale, height: CGFloat(rh) * scale)
            if metalLayer.drawableSize != targetDrawable {
                metalLayer.drawableSize = targetDrawable
            }
        }
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutCount += 1
        let scale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        let logicalScale = window?.screen.scale ?? UIScreen.main.scale

        let rw = max(1, Int(bounds.width.rounded()))
        let rh = max(1, Int(bounds.height.rounded()))
        let sizeChanged = (lastRoundedBounds?.w != rw || lastRoundedBounds?.h != rh)
        let orientationFlipped = lastRoundedBounds.map { ($0.w > $0.h) != (rw > rh) } ?? false

        if sizeChanged {
            lastRoundedBounds = (rw, rh)
            syncMetalLayerGeometry(forceDrawable: true)

            if orientationFlipped {
                // 等待 iOS 旋转动画落定到最终几何尺寸后，再同步一次 frame + drawableSize 并触发 mpv VO 重建
                settleWorkItem?.cancel()
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    self.syncMetalLayerGeometry(forceDrawable: true)
                    self.onOrientationLayoutSettled?()
                }
                settleWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: item)
            }
        }

        onLayoutStats?(layoutCount, bounds.size, metalLayer.drawableSize, logicalScale, scale)
    }
}

struct MpvVideoViewRepresentable: UIViewRepresentable {
    var renderPreset: PlayerRenderPreset = .preset8
    var lockDrawableAfterFirstFrame: Bool = false
    var onLayoutStats: ((Int, CGSize, CGSize, CGFloat, CGFloat) -> Void)? = nil
    var onOrientationLayoutSettled: (() -> Void)? = nil
    let onLayerReady: (CAMetalLayer) -> Void

    func makeUIView(context: Context) -> MpvMetalLayerView {
        let view = MpvMetalLayerView(frame: .zero)
        view.renderPreset = renderPreset
        view.lockDrawableAfterFirstFrame = lockDrawableAfterFirstFrame
        view.onLayoutStats = onLayoutStats
        view.onOrientationLayoutSettled = onOrientationLayoutSettled
        DispatchQueue.main.async {
            onLayerReady(view.metalLayer)
        }
        return view
    }

    func updateUIView(_ uiView: MpvMetalLayerView, context: Context) {
        uiView.renderPreset = renderPreset
        uiView.lockDrawableAfterFirstFrame = lockDrawableAfterFirstFrame
        uiView.onLayoutStats = onLayoutStats
        uiView.onOrientationLayoutSettled = onOrientationLayoutSettled
    }
}
