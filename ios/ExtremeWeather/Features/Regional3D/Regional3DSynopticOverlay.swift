import MapKit
import SwiftUI
import UIKit

enum Regional3DSynopticOverlay: String, CaseIterable, Identifiable, Hashable {
  case none
  case jmaSurface
  case pressure
  case height500
  case temperature850
  case humidity700
  case wind300
  case ascent500

  var id: String { rawValue }

  var title: String {
    switch self {
    case .none: "天気図なし"
    case .jmaSurface: "気象庁 実況地上天気図"
    case .pressure: "海面気圧・等圧線"
    case .height500: "500 hPa高度"
    case .temperature850: "850 hPa気温"
    case .humidity700: "700 hPa湿度"
    case .wind300: "300 hPa風"
    case .ascent500: "500 hPa上昇流"
    }
  }

  var shortTitle: String {
    switch self {
    case .none: "天気図"
    case .jmaSurface: "気象庁実況"
    case .pressure: "MSLP"
    case .height500: "Z500"
    case .temperature850: "T850"
    case .humidity700: "RH700"
    case .wind300: "風300"
    case .ascent500: "上昇流"
    }
  }

  var systemImage: String {
    switch self {
    case .none: "map"
    case .jmaSurface: "map.fill"
    case .pressure: "circle.grid.cross"
    case .height500: "square.3.layers.3d"
    case .temperature850: "thermometer.medium"
    case .humidity700: "humidity.fill"
    case .wind300: "wind"
    case .ascent500: "arrow.up.to.line"
    }
  }

  func isAvailable(in frame: RegionalWeatherFrame) -> Bool {
    if self == .none || self == .jmaSurface { return true }
    guard let fields = frame.synopticFields else { return false }
    let count = frame.width * frame.height
    switch self {
    case .none: return true
    case .jmaSurface: return true
    case .pressure: return fields.meanSeaLevelPressureHPa?.count == count
    case .height500: return fields.geopotentialHeight500M?.count == count
    case .temperature850: return fields.temperature850K?.count == count
    case .humidity700: return fields.relativeHumidity700?.count == count
    case .wind300:
      return fields.uWind300?.count == count && fields.vWind300?.count == count
    case .ascent500: return fields.verticalVelocity500?.count == count
    }
  }
}

@MainActor
enum Regional3DSynopticOverlayRenderer {
  static func composite(
    baseImage: UIImage,
    frame: RegionalWeatherFrame,
    overlay: Regional3DSynopticOverlay,
    jmaSurfaceChart: UIImage? = nil
  ) -> UIImage {
    if overlay == .jmaSurface, let jmaSurfaceChart {
      return compositeJMASurfaceChart(baseImage: baseImage, chart: jmaSurfaceChart)
    }
    guard overlay != .none,
          overlay.isAvailable(in: frame),
          let values = values(for: overlay, frame: frame) else { return baseImage }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    return UIGraphicsImageRenderer(size: baseImage.size, format: format).image { renderer in
      baseImage.draw(in: CGRect(origin: .zero, size: baseImage.size))
      drawHeatmap(
        values: values,
        frame: frame,
        overlay: overlay,
        size: baseImage.size,
        context: renderer.cgContext
      )
      drawContours(
        values: values,
        frame: frame,
        overlay: overlay,
        size: baseImage.size,
        context: renderer.cgContext
      )
    }
  }

  /// Builds a transparent, map-registered image for renderers that already
  /// own their basemap (for example Apple 3D). Keeping the meteorological
  /// layer separate avoids covering MapKit's satellite imagery and labels.
  static func transparentOverlay(
    frame: RegionalWeatherFrame,
    overlay: Regional3DSynopticOverlay,
    jmaSurfaceChart: UIImage? = nil,
    size: CGSize
  ) -> UIImage? {
    guard overlay != .none else { return nil }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = false
    if overlay == .jmaSurface {
      guard let jmaSurfaceChart else { return nil }
      return UIGraphicsImageRenderer(size: size, format: format).image { _ in
        // A transparent Apple-map overlay cannot use multiply against a baked
        // basemap. Preserve the published fronts/isobars with normal alpha and
        // let MapKit supply the terrain underneath.
        jmaSurfaceChart.draw(
          in: jmaSurfaceChartRect(size: size),
          blendMode: .normal,
          alpha: 0.68
        )
      }
    }
    guard overlay.isAvailable(in: frame),
          let values = values(for: overlay, frame: frame) else { return nil }
    return UIGraphicsImageRenderer(size: size, format: format).image { renderer in
      drawHeatmap(
        values: values,
        frame: frame,
        overlay: overlay,
        size: size,
        context: renderer.cgContext
      )
      drawContours(
        values: values,
        frame: frame,
        overlay: overlay,
        size: size,
        context: renderer.cgContext
      )
    }
  }

  private static func values(
    for overlay: Regional3DSynopticOverlay,
    frame: RegionalWeatherFrame
  ) -> [Float]? {
    guard let fields = frame.synopticFields else { return nil }
    switch overlay {
    case .none: return nil
    case .jmaSurface: return nil
    case .pressure: return fields.meanSeaLevelPressureHPa
    case .height500: return fields.geopotentialHeight500M
    case .temperature850: return fields.temperature850K?.map { $0 - 273.15 }
    case .humidity700: return fields.relativeHumidity700
    case .wind300:
      guard let u = fields.uWind300, let v = fields.vWind300, u.count == v.count else { return nil }
      return zip(u, v).map { hypot($0, $1) }
    case .ascent500: return fields.verticalVelocity500?.map { -$0 }
    }
  }

  private static func drawHeatmap(
    values: [Float],
    frame: RegionalWeatherFrame,
    overlay: Regional3DSynopticOverlay,
    size: CGSize,
    context: CGContext
  ) {
    let step = max(frame.width / 120, 2)
    for row in stride(from: 0, to: frame.height - step, by: step) {
      for column in stride(from: 0, to: frame.width - step, by: step) {
        let value = values[row * frame.width + column]
        let topLeft = point(
          latitude: frame.latitude(forRow: row),
          longitude: frame.longitude(forColumn: column),
          size: size
        )
        let bottomRight = point(
          latitude: frame.latitude(forRow: min(row + step, frame.height - 1)),
          longitude: frame.longitude(forColumn: min(column + step, frame.width - 1)),
          size: size
        )
        let rect = CGRect(
          x: min(topLeft.x, bottomRight.x),
          y: min(topLeft.y, bottomRight.y),
          width: abs(bottomRight.x - topLeft.x) + 1,
          height: abs(bottomRight.y - topLeft.y) + 1
        )
        context.setFillColor(color(value: value, overlay: overlay).cgColor)
        context.fill(rect)
      }
    }
  }

  private static func drawContours(
    values: [Float],
    frame: RegionalWeatherFrame,
    overlay: Regional3DSynopticOverlay,
    size: CGSize,
    context: CGContext
  ) {
    guard let interval = contourInterval(overlay) else { return }
    let step = max(frame.width / 180, 2)
    context.setStrokeColor(UIColor.white.withAlphaComponent(0.72).cgColor)
    context.setLineWidth(max(size.width / 900, 0.8))
    for row in stride(from: step, to: frame.height - step, by: step) {
      for column in stride(from: step, to: frame.width - step, by: step) {
        let index = row * frame.width + column
        let bucket = Int(floor(values[index] / interval))
        let westBucket = Int(floor(values[row * frame.width + column - step] / interval))
        let northBucket = Int(floor(values[(row - step) * frame.width + column] / interval))
        let center = point(
          latitude: frame.latitude(forRow: row),
          longitude: frame.longitude(forColumn: column),
          size: size
        )
        if bucket != westBucket {
          let end = point(
            latitude: frame.latitude(forRow: min(row + step, frame.height - 1)),
            longitude: frame.longitude(forColumn: column),
            size: size
          )
          context.move(to: center)
          context.addLine(to: end)
        }
        if bucket != northBucket {
          let end = point(
            latitude: frame.latitude(forRow: row),
            longitude: frame.longitude(forColumn: min(column + step, frame.width - 1)),
            size: size
          )
          context.move(to: center)
          context.addLine(to: end)
        }
      }
    }
    context.strokePath()
  }

  private static func point(latitude: Double, longitude: Double, size: CGSize) -> CGPoint {
    let mapPoint = MKMapPoint(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
    let u = (mapPoint.x - Regional3DMapDomain.mapRect.minX) / Regional3DMapDomain.mapRect.width
    let v = (mapPoint.y - Regional3DMapDomain.mapRect.minY) / Regional3DMapDomain.mapRect.height
    return CGPoint(x: u * size.width, y: v * size.height)
  }

  private static func color(value: Float, overlay: Regional3DSynopticOverlay) -> UIColor {
    let range: ClosedRange<Float>
    switch overlay {
    case .pressure: range = 980...1_036
    case .height500: range = 5_300...5_950
    case .temperature850: range = -25...35
    case .humidity700: range = 0.15...1
    case .wind300: range = 0...75
    case .ascent500: range = -0.4...1.6
    case .none, .jmaSurface: range = 0...1
    }
    let amount = CGFloat(min(max((value - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1))
    let hue: CGFloat
    switch overlay {
    case .temperature850: hue = 0.67 - amount * 0.67
    case .humidity700: hue = 0.58 - amount * 0.18
    case .wind300: hue = 0.58 + amount * 0.30
    case .ascent500: hue = 0.16 - amount * 0.16
    default: hue = 0.72 - amount * 0.48
    }
    return UIColor(hue: max(hue, 0), saturation: 0.82, brightness: 0.94, alpha: 0.24)
  }

  private static func contourInterval(_ overlay: Regional3DSynopticOverlay) -> Float? {
    switch overlay {
    case .pressure: 4
    case .height500: 60
    case .temperature850: 5
    case .humidity700: 0.1
    case .wind300: 10
    case .ascent500: 0.2
    case .none, .jmaSurface: nil
    }
  }

  private static func compositeJMASurfaceChart(baseImage: UIImage, chart: UIImage) -> UIImage {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    return UIGraphicsImageRenderer(size: baseImage.size, format: format).image { renderer in
      let rect = CGRect(origin: .zero, size: baseImage.size)
      baseImage.draw(in: rect)
      let chartRect = jmaSurfaceChartRect(size: baseImage.size)
      // The JMA chart uses a pale land/sea background. Multiply preserves the
      // app map and labels while retaining fronts, H/L marks and isobars. The
      // published chart projection is approximate here, so this is explicitly
      // a visual reference overlay rather than a gridded analysis field.
      chart.draw(in: chartRect, blendMode: .multiply, alpha: 0.82)
      chart.draw(in: chartRect, blendMode: .normal, alpha: 0.12)
      renderer.cgContext.setStrokeColor(UIColor.white.withAlphaComponent(0.32).cgColor)
      renderer.cgContext.setLineWidth(1)
      renderer.cgContext.stroke(rect.insetBy(dx: 0.5, dy: 0.5))
    }
  }

  private static func jmaSurfaceChartRect(size: CGSize) -> CGRect {
    let chartNorthWest = point(latitude: 60, longitude: 100, size: size)
    let chartSouthEast = point(latitude: 10, longitude: 160, size: size)
    return CGRect(
      x: min(chartNorthWest.x, chartSouthEast.x),
      y: min(chartNorthWest.y, chartSouthEast.y),
      width: abs(chartSouthEast.x - chartNorthWest.x),
      height: abs(chartSouthEast.y - chartNorthWest.y)
    )
  }
}
