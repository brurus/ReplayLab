import Foundation
import CoreLocation
import MapKit
import SwiftUI

// MARK: - 轨迹样式

struct LabStyle {
    var ghost = UIColor.systemGray
    var halo = UIColor.systemTeal
    var accent = UIColor.systemBlue
}

// MARK: - 轨迹 overlay

final class LabTraceOverlay: NSObject, MKOverlay {
    var segmentsFull: [[CLLocationCoordinate2D]] = []
    var segmentsDone: [[CLLocationCoordinate2D]] = []
    var flow: [[CLLocationCoordinate2D]] = []
    var pulse: Double = -1
    var doneVersion = 0
    var style = LabStyle()
    let boundingMapRect: MKMapRect
    let coordinate: CLLocationCoordinate2D

    init(style: LabStyle, coords: [CLLocationCoordinate2D]) {
        self.style = style
        var minLat = 90.0, maxLat = -90.0, minLon = 180.0, maxLon = -180.0
        for c in coords {
            minLat = min(minLat, c.latitude); maxLat = max(maxLat, c.latitude)
            minLon = min(minLon, c.longitude); maxLon = max(maxLon, c.longitude)
        }
        let sw = MKMapPoint(CLLocationCoordinate2D(latitude: minLat, longitude: minLon))
        let ne = MKMapPoint(CLLocationCoordinate2D(latitude: maxLat, longitude: maxLon))
        boundingMapRect = MKMapRect(x: min(sw.x, ne.x), y: min(sw.y, ne.y),
                                    width: max(abs(ne.x - sw.x), 1), height: max(abs(ne.y - sw.y), 1))
        coordinate = CLLocationCoordinate2D(latitude: (minLat+maxLat)/2, longitude: (minLon+maxLon)/2)
        super.init()
    }
}

// MARK: - 轨迹 renderer

final class LabTraceRenderer: MKOverlayPathRenderer {
    private let ov: LabTraceOverlay
    private var fullMapPts: [[MKMapPoint]] = []
    private var doneMapPts: [[MKMapPoint]] = []
    private var cachedDone = -1

    init(overlay: LabTraceOverlay) {
        self.ov = overlay
        super.init(overlay: overlay)
    }

    private func path(_ segs: [[MKMapPoint]]) -> CGMutablePath {
        let p = CGMutablePath()
        for seg in segs where seg.count >= 2 {
            p.move(to: point(for: seg[0]))
            p.addLines(between: seg.dropFirst().map { point(for: $0) })
        }
        return p
    }

    override func draw(_ mapRect: MKMapRect, zoomScale: MKZoomScale, in ctx: CGContext) {
        let zs = CGFloat(zoomScale)
        ctx.setLineCap(.round); ctx.setLineJoin(.round)
        if fullMapPts.isEmpty { fullMapPts = ov.segmentsFull.map { $0.map(MKMapPoint.init) } }
        if !fullMapPts.isEmpty {
            ctx.addPath(path(fullMapPts))
            ctx.setStrokeColor(ov.style.ghost.withAlphaComponent(0.3).cgColor)
            ctx.setLineWidth(2/zs); ctx.strokePath()
        }
        if !ov.segmentsDone.isEmpty {
            if cachedDone != ov.doneVersion {
                doneMapPts = ov.segmentsDone.map { $0.map(MKMapPoint.init) }
                cachedDone = ov.doneVersion
            }
            let p = path(doneMapPts)
            ctx.addPath(p)
            ctx.setStrokeColor(ov.style.halo.withAlphaComponent(0.5).cgColor)
            ctx.setLineWidth(10/zs); ctx.strokePath()
            ctx.addPath(p)
            ctx.setStrokeColor(ov.style.accent.cgColor)
            ctx.setLineWidth(6/zs); ctx.strokePath()
        }
        if !ov.flow.isEmpty {
            let fp = path(ov.flow.map { $0.map(MKMapPoint.init) })
            ctx.addPath(fp)
            ctx.setStrokeColor(ov.style.accent.withAlphaComponent(0.35).cgColor)
            ctx.setLineWidth(8/zs); ctx.strokePath()
            ctx.addPath(fp)
            ctx.setStrokeColor(ov.style.accent.withAlphaComponent(0.95).cgColor)
            ctx.setLineWidth(5/zs); ctx.strokePath()
        }
    }
}

// MARK: - 车头 annotation（全程唯一通道）

final class LabCarAnnotation: NSObject, MKAnnotation {
    var coord: CLLocationCoordinate2D
    var coordinate: CLLocationCoordinate2D { coord }
    init(coord: CLLocationCoordinate2D) { self.coord = coord; super.init() }
}

final class LabCarView: MKAnnotationView {
    private let marker = LabCarMarker(frame: CGRect(x: 0, y: 0, width: 160, height: 160))

    override init(annotation: MKAnnotation?, reuseIdentifier: String?) {
        super.init(annotation: annotation, reuseIdentifier: reuseIdentifier)
        bounds = CGRect(x: 0, y: 0, width: 160, height: 160)
        addSubview(marker)
        canShowCallout = false
        displayPriority = .defaultHigh
    }
    required init?(coder aDecoder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// 引擎逐帧同步波纹相位（不走 SwiftUI 8Hz 限频）
    func setPulse(_ p: Double) { marker.pulse = p }

    override func layoutSubviews() {
        super.layoutSubviews()
        marker.frame = bounds
    }
}

final class LabCarMarker: UIView {
    var pulse: Double = -1 {
        didSet { if oldValue != pulse { setNeedsDisplay() } }
    }
    override init(frame: CGRect) {
        super.init(frame: frame)
        isOpaque = false; backgroundColor = .clear; isUserInteractionEnabled = false
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func draw(_ rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        let c = CGPoint(x: rect.midX, y: rect.midY)
        let accent = UIColor.systemBlue, halo = UIColor.systemTeal
        ctx.setFillColor(accent.withAlphaComponent(0.4).cgColor)
        ctx.fillEllipse(in: CGRect(x: c.x-13, y: c.y-13, width: 26, height: 26))
        if pulse >= 0 {
            for off in [0.0, 0.5] {
                let ph = (pulse + off).truncatingRemainder(dividingBy: 1)
                let rr = 16 + 54 * ph
                let op = 0.75 * pow(1-ph, 1.6)
                let r = CGRect(x: c.x-rr, y: c.y-rr, width: 2*rr, height: 2*rr)
                ctx.setFillColor(halo.withAlphaComponent(op).cgColor); ctx.fillEllipse(in: r)
                ctx.setStrokeColor(accent.withAlphaComponent(op).cgColor)
                ctx.setLineWidth(2); ctx.strokeEllipse(in: r)
            }
        }
        let cr: CGFloat = 8
        let crect = CGRect(x: c.x-cr, y: c.y-cr, width: 2*cr, height: 2*cr)
        ctx.setFillColor(UIColor.white.cgColor); ctx.fillEllipse(in: crect)
        ctx.setStrokeColor(accent.cgColor); ctx.setLineWidth(3); ctx.strokeEllipse(in: crect)
    }
}
