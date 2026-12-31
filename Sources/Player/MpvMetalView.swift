import AVFoundation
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
/// 配合带 `VOCTRL_CHECK_EVENTS` 原生 resize 补丁的 MPVKit 1.0.26，
/// 在 layoutSubviews 中无动画实时同步 `metalLayer.frame` 与 `metalLayer.drawableSize`，
/// mpv 当帧触发 `VO_EVENT_RESIZE` 重算画幅与重建 swapchain，横竖屏切换 0 黑屏、0 重播、0 变形错位。
final class MpvMetalLayerView: UIView {
    let metalLayer = LgMetalLayer()
    let sampleBufferLayer = AVSampleBufferDisplayLayer()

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
        clipsToBounds = true
        let scale = UIScreen.main.nativeScale
        contentScaleFactor = scale
        metalLayer.contentsScale = scale
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        metalLayer.frame = bounds
        layer.addSublayer(metalLayer)

        sampleBufferLayer.backgroundColor = UIColor.black.cgColor
        sampleBufferLayer.isOpaque = true
        sampleBufferLayer.videoGravity = .resizeAspect
        sampleBufferLayer.frame = bounds
        sampleBufferLayer.isHidden = true
        layer.addSublayer(sampleBufferLayer)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutCount += 1
        let scale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        let logicalScale = window?.screen.scale ?? UIScreen.main.scale

        let rw = max(1, Int(bounds.width.rounded()))
        let rh = max(1, Int(bounds.height.rounded()))
        guard rw > 1, rh > 1 else { return }

        if lastRoundedBounds?.w != rw || lastRoundedBounds?.h != rh {
            lastRoundedBounds = (rw, rh)
            contentScaleFactor = scale
            let targetDrawable = CGSize(width: CGFloat(rw) * scale, height: CGFloat(rh) * scale)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            metalLayer.contentsScale = scale
            metalLayer.frame = bounds
            sampleBufferLayer.frame = bounds
            if !metalLayer.isHidden && metalLayer.drawableSize != targetDrawable {
                metalLayer.drawableSize = targetDrawable
            }
            CATransaction.commit()
        }

        onLayoutStats?(layoutCount, bounds.size, metalLayer.drawableSize, logicalScale, scale)
    }
}

final class MpvMetalHostContainerView: UIView {
    let metalView = MpvMetalLayerView(frame: .zero)

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        clipsToBounds = true
        metalView.frame = bounds
        metalView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        addSubview(metalView)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
}

struct MpvVideoViewRepresentable: UIViewRepresentable {
    var renderPreset: PlayerRenderPreset = .preset8
    var lockDrawableAfterFirstFrame: Bool = false
    var pipController: MpvPipController? = nil
    var onLayoutStats: ((Int, CGSize, CGSize, CGFloat, CGFloat) -> Void)? = nil
    var onSampleBufferLayerReady: ((AVSampleBufferDisplayLayer) -> Void)? = nil
    let onLayerReady: (CAMetalLayer) -> Void

    func makeUIView(context: Context) -> MpvMetalHostContainerView {
        let host = MpvMetalHostContainerView(frame: .zero)
        let view = host.metalView
        view.renderPreset = renderPreset
        view.lockDrawableAfterFirstFrame = lockDrawableAfterFirstFrame
        view.onLayoutStats = onLayoutStats
        DispatchQueue.main.async {
            pipController?.bindViews(hostContainerView: host, metalView: view)
            onSampleBufferLayerReady?(view.sampleBufferLayer)
            onLayerReady(view.metalLayer)
        }
        return host
    }

    func updateUIView(_ uiView: MpvMetalHostContainerView, context: Context) {
        let view = uiView.metalView
        view.renderPreset = renderPreset
        view.lockDrawableAfterFirstFrame = lockDrawableAfterFirstFrame
        view.onLayoutStats = onLayoutStats
        pipController?.bindViews(hostContainerView: uiView, metalView: view)
    }
}
