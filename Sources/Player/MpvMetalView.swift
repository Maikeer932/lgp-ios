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
/// 根据 MPVKit `context_moltenvk.m` 源码，moltenvk_control 返回 VO_NOTIMPL，
/// 仅在 VO init/reconfig 时读取 `layer.drawableSize`。
/// 因此在方向翻转动画彻底落定（0.35s）后，先无动画精确同步 `frame` 与 `drawableSize`，
/// 再回调 controller 在 mpvCommandQueue 同步执行 `vid=no -> vid=auto` 强制销毁并重建 VO，
/// 使横屏片与竖屏片在任意方向切换后均按真实新分辨率 1:1 重新计算画幅，彻底杜绝变形与错位。
final class MpvMetalLayerView: UIView {
    let metalLayer = LgMetalLayer()

    var renderPreset: PlayerRenderPreset = .preset8
    var lockDrawableAfterFirstFrame: Bool = false
    private(set) var layoutCount: Int = 0
    private var lastSettledOrientation: Bool? = nil // true = landscape, false = portrait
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
        clipsToBounds = true
        let scale = UIScreen.main.nativeScale
        contentScaleFactor = scale
        metalLayer.contentsScale = scale
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        metalLayer.frame = bounds
        layer.addSublayer(metalLayer)
    }

    private func syncLayerFrameAndDrawable() {
        let rw = max(1, Int(bounds.width.rounded()))
        let rh = max(1, Int(bounds.height.rounded()))
        guard rw > 1, rh > 1 else { return }
        let scale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        contentScaleFactor = scale
        let targetDrawable = CGSize(width: CGFloat(rw) * scale, height: CGFloat(rh) * scale)

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.contentsScale = scale
        metalLayer.frame = bounds
        if metalLayer.drawableSize != targetDrawable {
            metalLayer.drawableSize = targetDrawable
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
        guard rw > 1, rh > 1 else { return }

        let sizeChanged = (lastRoundedBounds?.w != rw || lastRoundedBounds?.h != rh)
        let isNowLandscape = rw > rh

        if sizeChanged {
            lastRoundedBounds = (rw, rh)
            syncLayerFrameAndDrawable()

            if let prevLandscape = lastSettledOrientation, prevLandscape != isNowLandscape {
                // 等待 iOS 旋转动画彻底结束后再最终同步 drawableSize 并触发同步 VO 重建
                settleWorkItem?.cancel()
                let item = DispatchWorkItem { [weak self] in
                    guard let self else { return }
                    let finalW = max(1, Int(self.bounds.width.rounded()))
                    let finalH = max(1, Int(self.bounds.height.rounded()))
                    guard finalW > 1, finalH > 1 else { return }
                    self.lastSettledOrientation = (finalW > finalH)
                    self.syncLayerFrameAndDrawable()
                    self.onOrientationLayoutSettled?()
                }
                settleWorkItem = item
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
            } else if lastSettledOrientation == nil {
                lastSettledOrientation = isNowLandscape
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
