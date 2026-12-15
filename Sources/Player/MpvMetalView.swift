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

/// 基于子图层 LgMetalLayer 的 libmpv 渲染宿主视图（严格对齐 MPVKit Issue #3 官方解法）：
/// - 起播后绝不手动改写 metalLayer.drawableSize（避免与 MoltenVK/mpv 内部 dwidth/dheight 撕裂导致切回变形或错位）；
/// - 统一使用 contentsGravity = .resizeAspect 保持严格等比居中；
/// - 当原生竖屏视频（videoHeight > videoWidth）从横屏切到竖屏时，通过纯几何等比缩放把中央竖屏画面无损放大贴合竖屏全宽，
///   切回横屏立即复原 CATransform3DIdentity，保证横屏片与竖屏片来回切换 100% 不变形、不错位、零闪烁。
final class MpvMetalLayerView: UIView {
    let metalLayer = LgMetalLayer()

    var renderPreset: PlayerRenderPreset = .preset8
    var lockDrawableAfterFirstFrame: Bool = false
    var videoWidth: Int = 0 {
        didSet {
            if videoWidth != oldValue {
                applyLayerGeometry()
            }
        }
    }
    var videoHeight: Int = 0 {
        didSet {
            if videoHeight != oldValue {
                applyLayerGeometry()
            }
        }
    }

    private(set) var layoutCount: Int = 0
    private var initialCanvasSize: CGSize? = nil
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
        metalLayer.contentsGravity = .resizeAspect
        metalLayer.masksToBounds = true
        metalLayer.framebufferOnly = true
        metalLayer.isOpaque = true
        metalLayer.backgroundColor = UIColor.black.cgColor
        metalLayer.frame = bounds
        layer.addSublayer(metalLayer)
    }

    private func applyLayerGeometry() {
        let bw = bounds.width
        let bh = bounds.height
        guard bw > 1, bh > 1 else { return }

        if initialCanvasSize == nil {
            initialCanvasSize = bounds.size
        }

        let scale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        contentScaleFactor = scale

        // 计算是否需要为「横屏起播的原生竖屏视频在竖屏模式下」做无损居中放大，消去横屏画布两侧黑边
        var extraScale: CGFloat = 1.0
        if let initSize = initialCanvasSize,
           initSize.width > initSize.height, // 起播时为横屏画布
           bh > bw,                           // 当前已切到竖屏
           videoWidth > 0, videoHeight > 0,
           videoHeight > videoWidth {         // 原生竖屏视频
            let videoAspect = CGFloat(videoWidth) / CGFloat(videoHeight)
            // 横屏画布中，竖屏视频的实际渲染尺寸（高度占满 initSize.height）
            let renderedWInCanvas = min(initSize.width, initSize.height * videoAspect)
            let renderedHInCanvas = renderedWInCanvas / videoAspect
            // .resizeAspect 把 initSize 等比缩放到当前竖屏 bounds 后的基础缩放比
            let baseFitScale = min(bw / initSize.width, bh / initSize.height)
            let displayedW = renderedWInCanvas * baseFitScale
            let displayedH = renderedHInCanvas * baseFitScale
            if displayedW > 1, displayedH > 1 {
                let targetScale = min(bw / displayedW, bh / displayedH)
                if targetScale.isFinite && targetScale > 1.02 && targetScale <= 3.5 {
                    extraScale = targetScale
                }
            }
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        metalLayer.contentsScale = scale
        metalLayer.contentsGravity = .resizeAspect
        metalLayer.transform = CATransform3DIdentity
        metalLayer.frame = bounds
        if extraScale > 1.01 {
            metalLayer.transform = CATransform3DMakeScale(extraScale, extraScale, 1.0)
        }
        CATransaction.commit()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layoutCount += 1
        let scale = window?.screen.nativeScale ?? UIScreen.main.nativeScale
        let logicalScale = window?.screen.scale ?? UIScreen.main.scale
        applyLayerGeometry()
        onLayoutStats?(layoutCount, bounds.size, metalLayer.drawableSize, logicalScale, scale)
    }
}

struct MpvVideoViewRepresentable: UIViewRepresentable {
    var renderPreset: PlayerRenderPreset = .preset8
    var lockDrawableAfterFirstFrame: Bool = false
    var videoWidth: Int = 0
    var videoHeight: Int = 0
    var onLayoutStats: ((Int, CGSize, CGSize, CGFloat, CGFloat) -> Void)? = nil
    let onLayerReady: (CAMetalLayer) -> Void

    func makeUIView(context: Context) -> MpvMetalLayerView {
        let view = MpvMetalLayerView(frame: .zero)
        view.renderPreset = renderPreset
        view.lockDrawableAfterFirstFrame = lockDrawableAfterFirstFrame
        view.videoWidth = videoWidth
        view.videoHeight = videoHeight
        view.onLayoutStats = onLayoutStats
        DispatchQueue.main.async {
            onLayerReady(view.metalLayer)
        }
        return view
    }

    func updateUIView(_ uiView: MpvMetalLayerView, context: Context) {
        uiView.renderPreset = renderPreset
        uiView.lockDrawableAfterFirstFrame = lockDrawableAfterFirstFrame
        uiView.videoWidth = videoWidth
        uiView.videoHeight = videoHeight
        uiView.onLayoutStats = onLayoutStats
    }
}
