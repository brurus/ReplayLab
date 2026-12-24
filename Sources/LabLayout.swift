import Foundation
import CoreLocation
import SwiftUI

// MARK: - 画幅系统（逐字移植 route-map-studio/src/video/config.ts + layout.ts）
//
// 三套画幅各有独立的 HUD 坐标、镜头取景框与相机 padding；9:16 额外带小红书遮挡区，
// 16:9 横屏左侧压暗（leftFade）。所有数值按参考画布归一化，运行时按实际视图尺寸缩放。

enum HUDAspect: String, CaseIterable, Identifiable {
    case nineSixteen = "9:16"
    case threeFour = "3:4"
    case sixteenNine = "16:9"

    var id: String { rawValue }
    var title: String {
        switch self {
        case .nineSixteen: return "9:16 竖屏"
        case .threeFour: return "3:4 竖图"
        case .sixteenNine: return "16:9 横屏"
        }
    }
    var canvas: CGSize {
        switch self {
        case .nineSixteen: return CGSize(width: 1080, height: 1920)
        case .threeFour: return CGSize(width: 1080, height: 1440)
        case .sixteenNine: return CGSize(width: 1920, height: 1080)
        }
    }
    static let storeKey = "lab.aspect"
    static var saved: HUDAspect {
        get { HUDAspect(rawValue: UserDefaults.standard.string(forKey: storeKey) ?? "") ?? .nineSixteen }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: storeKey) }
    }
}

/// 画幅布局（归一化比例 + 参考画布像素），对齐 layout.ts getLayout(aspect)
struct LabLayout {
    let aspect: HUDAspect
    let canvas: CGSize
    let side: CGFloat            // 左边距（px）
    let contentRight: CGFloat    // HUD 内容右边界
    let topY: CGFloat            // 顶栏起点
    let cardY: CGFloat           // 地标卡 / 总结卡顶边
    let panelY: CGFloat          // 底部仪表盘顶边
    let panelH: CGFloat
    let panelW: CGFloat
    let topFadeEnd: CGFloat      // 顶部压暗渐变结束位置（距顶）
    let bottomFadeStart: CGFloat // 底部压暗渐变起点（距底）
    let leftFade: Bool           // 横屏左侧压暗
    let travelTop: CGFloat       // 穿行相机 padding.top（px）
    let travelLeft: CGFloat      // 穿行相机 padding.left（px）
    let fitTop: CGFloat, fitBottom: CGFloat, fitLeft: CGFloat, fitRight: CGFloat
    let safeZones: [(x: CGFloat, y: CGFloat, w: CGFloat, h: CGFloat, label: String)]

    init(aspect: HUDAspect) {
        self.aspect = aspect
        let W = aspect.canvas.width, H = aspect.canvas.height
        self.canvas = aspect.canvas
        if aspect == .sixteenNine {
            let panelH: CGFloat = 124
            let panelY = H - panelH - 48
            self.side = 64; self.contentRight = 920
            self.topY = 56; self.cardY = 268
            self.panelY = panelY; self.panelH = panelH; self.panelW = 856
            self.topFadeEnd = 520; self.bottomFadeStart = 340
            self.leftFade = true
            self.travelTop = 120; self.travelLeft = 620
            self.fitTop = 110; self.fitBottom = 120; self.fitLeft = 700; self.fitRight = 90
            self.safeZones = []
        } else {
            let isTall = aspect == .nineSixteen
            let topY: CGFloat = isTall ? 168 : 72
            let cardY = topY + 212
            let panelH: CGFloat = 124
            let panelY: CGFloat = isTall ? 1592 : H - panelH - 64
            self.side = 48; self.contentRight = 940
            self.topY = topY; self.cardY = cardY
            self.panelY = panelY; self.panelH = panelH; self.panelW = 940 - 20 - 48
            self.topFadeEnd = cardY + 380
            self.bottomFadeStart = H - panelY + 232
            self.leftFade = false
            self.travelTop = CGFloat(round(H * 0.24)); self.travelLeft = 0
            self.fitTop = cardY + 180; self.fitBottom = H - panelY + 72
            self.fitLeft = 70; self.fitRight = 190
            self.safeZones = isTall
                ? [(0, 0, W, 160, "顶部遮挡区"),
                   (0, 1700, W, 220, "标题 / 评论区"),
                   (940, 900, 140, 800, "点赞收藏")]
                : []
        }
    }

    /// 归一化相机 padding（供 FrameState 逐帧插值）
    var travelPad: (top: Double, bottom: Double, left: Double, right: Double) {
        (Double(travelTop / canvas.height), 0, Double(travelLeft / canvas.width), 0)
    }
    var fitPad: (top: Double, bottom: Double, left: Double, right: Double) {
        (Double(fitTop / canvas.height), Double(fitBottom / canvas.height),
         Double(fitLeft / canvas.width), Double(fitRight / canvas.width))
    }

    /// 按实际视图尺寸缩放参考画布像素值
    func scale(to view: CGSize) -> (sx: CGFloat, sy: CGFloat) {
        (view.width / canvas.width, view.height / canvas.height)
    }
}

/// 小红书遮挡区预览遮罩（仅实验室预览显示，纯净预览隐藏）
struct SafeZonesOverlay: View {
    let layout: LabLayout
    var body: some View {
        GeometryReader { g in
            let (sx, sy) = layout.scale(to: g.size)
            ZStack(alignment: .topLeading) {
                ForEach(Array(layout.safeZones.enumerated()), id: \.offset) { _, z in
                    Rectangle()
                        .fill(Color.red.opacity(0.16))
                        .overlay(Rectangle().stroke(Color.red.opacity(0.55),
                                                    style: StrokeStyle(lineWidth: 1, dash: [5, 4])))
                        .overlay(Text(z.label)
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Color.red.opacity(0.9))
                            .padding(.horizontal, 4))
                        .frame(width: z.w * sx, height: z.h * sy)
                        .position(x: (z.x + z.w / 2) * sx, y: (z.y + z.h / 2) * sy)
                }
            }
        }
        .allowsHitTesting(false)
    }
}
