import MapKit
import RealityKit
import SwiftUI
import UIKit

enum Regional3DRenderQuality: String, CaseIterable, Identifiable {
  case automatic
  case detailed
  case light

  var id: String { rawValue }

  var title: String {
    switch self {
    case .automatic: "自動"
    case .detailed: "高画質"
    case .light: "軽量"
    }
  }

  var systemImage: String {
    switch self {
    case .automatic: "gauge.with.dots.needle.67percent"
    case .detailed: "sparkles.rectangle.stack"
    case .light: "leaf"
    }
  }

  var meshStep: Int {
    switch self {
    case .automatic: 3
    case .detailed: 2
    case .light: 8
    }
  }

  var mapPixelWidth: CGFloat {
    switch self {
    case .automatic: 900
    case .detailed: 2_560
    case .light: 480
    }
  }

}

enum Regional3DCameraMode: String, CaseIterable, Identifiable {
  case overview
  case flight
  case cloud

  var id: String { rawValue }
}

final class Regional3DCompositeCameraState {
  struct Snapshot {
    var position: SIMD3<Float>
    var forward: SIMD3<Float>
    var right: SIMD3<Float>
    var up: SIMD3<Float>
    var fovScale: Float
    var usesHorizontalFov: Bool
    var verticalCompressionOverride: Float?
    var prefersResponsiveUpdates: Bool
    var distance: Float
    var isValid: Bool
  }

  private let lock = NSLock()
  private var storage = Snapshot(
    position: SIMD3<Float>(0, 1, 3),
    forward: SIMD3<Float>(0, -0.2, -1),
    right: SIMD3<Float>(1, 0, 0),
    up: SIMD3<Float>(0, 1, 0),
    fovScale: 0.42,
    usesHorizontalFov: false,
    verticalCompressionOverride: nil,
    prefersResponsiveUpdates: false,
    distance: 3.25,
    isValid: false
  )

  func publish(
    position: SIMD3<Float>,
    forward: SIMD3<Float>,
    right: SIMD3<Float>,
    up: SIMD3<Float>,
    fovScale: Float,
    usesHorizontalFov: Bool = false,
    verticalCompressionOverride: Float? = nil,
    prefersResponsiveUpdates: Bool = false,
    distance: Float
  ) {
    lock.lock()
    storage = Snapshot(
      position: position,
      forward: forward,
      right: right,
      up: up,
      fovScale: fovScale,
      usesHorizontalFov: usesHorizontalFov,
      verticalCompressionOverride: verticalCompressionOverride,
      prefersResponsiveUpdates: prefersResponsiveUpdates,
      distance: distance,
      isValid: true
    )
    lock.unlock()
  }

  func snapshot() -> Snapshot {
    lock.lock()
    defer { lock.unlock() }
    return storage
  }
}

struct Regional3DFlightZoomMotion {
  private var startDistance: Float = 1
  private var targetDistance: Float = 1
  private var animationStart: CFTimeInterval = 0
  private var animationDuration: CFTimeInterval = 0
  private var nextAnimationStart: CFTimeInterval = 0
  private var zoomsInNext = true

  mutating func reset(
    distance: Float,
    at timestamp: CFTimeInterval,
    delay: CFTimeInterval = 1.2
  ) {
    startDistance = distance
    targetDistance = distance
    animationStart = timestamp
    animationDuration = 0
    nextAnimationStart = timestamp + delay
    zoomsInNext = distance >= 0.82
  }

  mutating func step(
    at timestamp: CFTimeInterval,
    currentDistance: Float
  ) -> (distance: Float, startedTarget: Float?, duration: CFTimeInterval?) {
    if animationDuration > 0 {
      let progress = min(max((timestamp - animationStart) / animationDuration, 0), 1)
      let eased = Float(0.5 - cos(progress * .pi) * 0.5)
      let distance = startDistance + (targetDistance - startDistance) * eased
      if progress >= 1 {
        animationDuration = 0
        nextAnimationStart = timestamp + Double.random(in: 1.1...2.6)
      }
      return (distance, nil, nil)
    }

    guard timestamp >= nextAnimationStart else {
      return (currentDistance, nil, nil)
    }
    startDistance = currentDistance
    targetDistance = zoomsInNext
      ? Float.random(in: 0.46...0.70)
      : Float.random(in: 0.94...1.30)
    zoomsInNext.toggle()
    animationStart = timestamp
    animationDuration = Double.random(in: 4.2...6.8)
    return (currentDistance, targetDistance, animationDuration)
  }
}

struct Regional3DFlightOrbitMotion {
  private(set) var angularVelocity: Float = 0.10
  private var lastTimestamp: CFTimeInterval?
  private var resumeAt: CFTimeInterval = 0

  mutating func reset(at timestamp: CFTimeInterval, delay: CFTimeInterval = 0.6) {
    angularVelocity = Float.random(in: 0.085...0.125)
    lastTimestamp = timestamp
    resumeAt = timestamp + delay
  }

  mutating func pause(at timestamp: CFTimeInterval, duration: CFTimeInterval = 3.5) {
    lastTimestamp = timestamp
    resumeAt = timestamp + duration
  }

  mutating func yawDelta(at timestamp: CFTimeInterval) -> Float {
    defer { lastTimestamp = timestamp }
    guard timestamp >= resumeAt, let lastTimestamp else { return 0 }
    let elapsed = min(max(timestamp - lastTimestamp, 0), 0.10)
    return angularVelocity * Float(elapsed)
  }
}

enum Regional3DMapDomain {
  static let westLongitude = 100.0
  static let eastLongitude = 170.0
  static let northLatitude = 55.0
  static let southLatitude = 0.0
  static let planeDepth: Float = 2.0

  static var mapRect: MKMapRect {
    let northWest = MKMapPoint(CLLocationCoordinate2D(latitude: northLatitude, longitude: westLongitude))
    let southEast = MKMapPoint(CLLocationCoordinate2D(latitude: southLatitude, longitude: eastLongitude))
    return MKMapRect(
      x: min(northWest.x, southEast.x),
      y: min(northWest.y, southEast.y),
      width: abs(southEast.x - northWest.x),
      height: abs(southEast.y - northWest.y)
    )
  }

  static var aspectRatio: Float {
    Float(mapRect.width / mapRect.height)
  }

  static var planeWidth: Float {
    planeDepth * aspectRatio
  }

  static func position(latitude: Double, longitude: Double) -> SIMD2<Float> {
    let point = MKMapPoint(CLLocationCoordinate2D(latitude: latitude, longitude: longitude))
    let u = Float((point.x - mapRect.minX) / mapRect.width)
    let v = Float((point.y - mapRect.minY) / mapRect.height)
    return SIMD2<Float>((u - 0.5) * planeWidth, (v - 0.5) * planeDepth)
  }

  static func coordinate(position: SIMD2<Float>) -> CLLocationCoordinate2D {
    let u = min(max(position.x / planeWidth + 0.5, 0), 1)
    let v = min(max(position.y / planeDepth + 0.5, 0), 1)
    return MKMapPoint(
      x: mapRect.minX + Double(u) * mapRect.width,
      y: mapRect.minY + Double(v) * mapRect.height
    ).coordinate
  }
}

private enum Regional3DPublicMapError: LocalizedError {
  case missingBundledImage

  var errorDescription: String? {
    "Public Domainの西太平洋ベース地図を読み込めませんでした"
  }
}

@MainActor
enum Regional3DPublicMapProvider {
  static let sourceTitle = "Natural Earth II (Public Domain)"
  static let sourceURL = URL(
    string: "https://www.naturalearthdata.com/downloads/50m-raster-data/50m-natural-earth-2/"
  )!

  private static var renderedImages: [String: UIImage] = [:]

  static func makeMapImage(
    quality: Regional3DRenderQuality,
    subduedForSynopticOverlay: Bool
  ) throws -> UIImage {
    let cacheKey = "\(quality.rawValue)-\(subduedForSynopticOverlay ? "subdued" : "physical")"
    if let cached = renderedImages[cacheKey] {
      return cached
    }
    guard let source = UIImage(named: "Regional3DPublicBaseMap") else {
      throw Regional3DPublicMapError.missingBundledImage
    }

    let width = quality.mapPixelWidth
    let size = CGSize(
      width: width,
      height: width / CGFloat(Regional3DMapDomain.aspectRatio)
    )
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    format.opaque = true
    let rendered = UIGraphicsImageRenderer(size: size, format: format).image { context in
      let bounds = CGRect(origin: .zero, size: size)
      UIColor(red: 0.42, green: 0.68, blue: 0.82, alpha: 1).setFill()
      context.fill(bounds)
      source.draw(
        in: bounds,
        blendMode: .normal,
        alpha: subduedForSynopticOverlay ? 0.48 : 1
      )
      if subduedForSynopticOverlay {
        UIColor(white: 0.96, alpha: 0.34).setFill()
        context.fill(bounds)
      }
    }
    renderedImages[cacheKey] = rendered
    return rendered
  }
}

private enum Regional3DLocalMapSnapshotError: Error {
  case missingImage
}

/// Camera-centred Apple imagery used only while RealityKit is close enough for
/// the bundled public-domain overview texture to run out of useful pixels.
/// Images stay in a small memory cache and are never persisted as map tiles.
@MainActor
enum Regional3DLocalMapSnapshotProvider {
  static let sourceTitle = "Apple Maps imagery (MapKit)"
  static let sourceURL = URL(string: "https://www.apple.com/maps/")!

  private static var renderedImages: [String: UIImage] = [:]
  private static var cacheOrder: [String] = []
  private static let maximumCachedImages = 2

  static func makeMapImage(
    request: Regional3DLocalTerrainRequest
  ) async throws -> UIImage {
    if let cached = renderedImages[request.cacheKey] {
      return cached
    }

    let northWest = MKMapPoint(CLLocationCoordinate2D(
      latitude: request.northLatitude,
      longitude: request.westLongitude
    ))
    let southEast = MKMapPoint(CLLocationCoordinate2D(
      latitude: request.southLatitude,
      longitude: request.eastLongitude
    ))
    let mapRect = MKMapRect(
      x: min(northWest.x, southEast.x),
      y: min(northWest.y, southEast.y),
      width: abs(southEast.x - northWest.x),
      height: abs(southEast.y - northWest.y)
    )
    let pointWidth: CGFloat = 1_120
    let pointHeight = min(
      max(pointWidth * CGFloat(mapRect.height / max(mapRect.width, 1)), 720),
      1_120
    )
    let options = MKMapSnapshotter.Options()
    options.mapRect = mapRect
    options.size = CGSize(width: pointWidth, height: pointHeight)
    options.traitCollection = UITraitCollection(displayScale: 2)
    options.preferredConfiguration = MKImageryMapConfiguration(elevationStyle: .flat)

    let snapshotter = MKMapSnapshotter(options: options)
    let snapshot: MKMapSnapshotter.Snapshot = try await withCheckedThrowingContinuation {
      continuation in
      snapshotter.start { snapshot, error in
        if let snapshot {
          continuation.resume(returning: snapshot)
        } else {
          continuation.resume(throwing: error ?? Regional3DLocalMapSnapshotError.missingImage)
        }
      }
    }
    try Task.checkCancellation()
    let image = featherEdges(of: snapshot.image)
    renderedImages[request.cacheKey] = image
    cacheOrder.removeAll { $0 == request.cacheKey }
    cacheOrder.append(request.cacheKey)
    while cacheOrder.count > maximumCachedImages {
      let evicted = cacheOrder.removeFirst()
      renderedImages[evicted] = nil
    }
    return image
  }

  private static func featherEdges(of image: UIImage) -> UIImage {
    let maskWidth = 256
    let maskHeight = 256
    var pixels = [UInt8](repeating: 0, count: maskWidth * maskHeight * 4)
    for row in 0..<maskHeight {
      for column in 0..<maskWidth {
        let horizontalEdge = Float(min(column, maskWidth - 1 - column)) / Float(maskWidth)
        let verticalEdge = Float(min(row, maskHeight - 1 - row)) / Float(maskHeight)
        let edge = min(horizontalEdge, verticalEdge)
        let wave = (
          sin(Float(column) * 0.137)
            + sin(Float(row) * 0.193)
            + sin(Float(column + row) * 0.071)
        ) * 0.0035
        let waveGuard = min(max(edge / 0.030, 0), 1)
        let irregularEdge = max(edge + wave * waveGuard, 0)
        // A broad, slightly irregular transition prevents the satellite
        // snapshot from reading as a dark rectangular tile over the regional
        // relief when its ocean/seasonal color differs from the base map.
        let normalized = min(max((irregularEdge - 0.004) / 0.145, 0), 1)
        let feather = normalized * normalized * (3 - 2 * normalized)
        let value = UInt8((feather * 255).rounded())
        let offset = (row * maskWidth + column) * 4
        pixels[offset] = value
        pixels[offset + 1] = value
        pixels[offset + 2] = value
        pixels[offset + 3] = value
      }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
          let mask = CGImage(
            width: maskWidth,
            height: maskHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: maskWidth * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(
              rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
                | CGBitmapInfo.byteOrder32Big.rawValue
            ),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
          ) else {
      return image
    }

    let format = UIGraphicsImageRendererFormat()
    format.scale = image.scale
    format.opaque = false
    return UIGraphicsImageRenderer(size: image.size, format: format).image { _ in
      let bounds = CGRect(origin: .zero, size: image.size)
      image.draw(in: bounds)
      UIImage(cgImage: mask).draw(
        in: bounds,
        blendMode: .destinationIn,
        alpha: 1
      )
    }
  }
}

struct Regional3DLocalSurface {
  let request: Regional3DLocalTerrainRequest
  let terrainGrid: Regional3DTerrainGrid?
  let mapImage: UIImage

  var revision: String {
    "\(request.cacheKey)|\(terrainGrid?.revision ?? "flat")"
  }
}

final class Regional3DRealityKitContainerView: UIView {
  let arView: ARView
  private var renderScale: CGFloat

  init(arView: ARView, renderScale: CGFloat) {
    self.arView = arView
    self.renderScale = renderScale
    super.init(frame: .zero)
    clipsToBounds = true
    isOpaque = true
    backgroundColor = UIColor(red: 0.035, green: 0.055, blue: 0.085, alpha: 1)
    addSubview(arView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func updateRenderScale(_ value: CGFloat) {
    let clamped = min(max(value, 0.32), 1.0)
    guard abs(renderScale - clamped) > 0.001 else { return }
    renderScale = clamped
    setNeedsLayout()
  }

  func setRenderingSuspended(_ suspended: Bool) {
    guard isHidden != suspended || arView.isHidden != suspended else { return }
    isHidden = suspended
    arView.isHidden = suspended
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    guard bounds.width > 0, bounds.height > 0 else { return }
    let scale = min(max(renderScale, 0.32), 1.0)
    arView.transform = .identity
    arView.bounds = CGRect(
      origin: .zero,
      size: CGSize(width: bounds.width * scale, height: bounds.height * scale)
    )
    arView.center = CGPoint(x: bounds.midX, y: bounds.midY)
    arView.transform = CGAffineTransform(scaleX: 1 / scale, y: 1 / scale)
  }
}

struct Regional3DRealityKitView: UIViewRepresentable {
  var frame: RegionalWeatherFrame
  var cycloneFocus: RegionalTropicalCycloneCandidate?
  var observation: RegionalHimawariObservation?
  var mapImage: UIImage?
  var terrainGrid: Regional3DTerrainGrid?
  var localSurface: Regional3DLocalSurface?
  var quality: Regional3DRenderQuality
  var showsClouds: Bool
  var showsObservation: Bool
  var showsPrecipitation: Bool
  var showsOrographicInfluence: Bool
  var showsWinterSnowCloudDiagnosis: Bool
  var isDemoWeather: Bool = false
  @Binding var cameraMode: Regional3DCameraMode
  var cameraHandoff: Regional3DHybridCameraHandoff?
  var preferredFlightCoordinate: CLLocationCoordinate2D?
  var showsPreferredFlightMarker: Bool = true
  var compositeCameraState: Regional3DCompositeCameraState
  var cameraResetToken: Int
  var cameraZoomCommand: Int
  var cameraZoomDirection: Float
  var verticalScale: Regional3DVerticalScale
  var nowcastObservationWeight: Float
  var isRenderingSuspended: Bool = false
  @Binding var cameraYaw: Float
  @Binding var cameraDistance: Float
  @Binding var prefersDetailedMap: Bool
  @Binding var localTerrainRequest: Regional3DLocalTerrainRequest?

  private static let cloudToneTexture: TextureResource? = {
    let width = 128
    let height = 128
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
      for x in 0..<width {
        let u = Float(x) / Float(width - 1)
        let v = Float(y) / Float(height - 1)
        let dx = (u - 0.5) * 2
        let dy = (v - 0.5) * 2
        let radius = sqrt(dx * dx + dy * dy * 0.88)
        let angle = atan2(dy, dx)
        let boundary = 0.84
          + sin(angle * 3 + 0.8) * 0.085
          + sin(angle * 5 - 1.2) * 0.045
          + sin(angle * 9 + 0.35) * 0.025
        let feather = min(max((boundary - radius) / 0.31, 0), 1)
        let softEdge = feather * feather * (3 - 2 * feather)
        let wave1 = sin(u * Float.pi * 7 + v * 4.2) * 0.055
        let wave2 = sin(u * Float.pi * 15 - v * 8.1) * 0.026
        let fiber = wave1 + wave2
        let alphaBase = softEdge * (0.88 + fiber)
        let alpha = min(max(alphaBase, 0), 0.96)
        let toneBase = 0.72 + (1 - v) * 0.18 + fiber * 0.45
        let tone = min(max(toneBase, 0.60), 0.98)
        let red = min(max(tone * alpha * 255, 0), 255)
        let green = min(red + alpha * 3, 255)
        let blue = min(red + alpha * 6, 255)
        let offset = (y * width + x) * 4
        pixels[offset] = UInt8(red)
        pixels[offset + 1] = UInt8(green)
        pixels[offset + 2] = UInt8(blue)
        pixels[offset + 3] = UInt8(alpha * 255)
      }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
          let image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(
              rawValue: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
            ),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
          ) else {
      return nil
    }
    return try? TextureResource.generate(
      from: image,
      withName: "RegionalCloudSoftVolume",
      options: TextureResource.CreateOptions(semantic: .color)
    )
  }()

  private static let rainCurtainTexture: TextureResource? = {
    let width = 96
    let height = 256
    var pixels = [UInt8](repeating: 0, count: width * height * 4)
    for row in 0..<height {
      for column in 0..<width {
        let u = Float(column) / Float(width - 1)
        let v = Float(row) / Float(height - 1)
        let horizontalDistance = min(u, 1 - u)
        let edge = min(max((horizontalDistance - 0.015) / 0.24, 0), 1)
        let topFeather = min(max(v / 0.10, 0), 1)
        let bottomFeather = min(max((1 - v) / 0.12, 0), 1)
        let vertical = topFeather * bottomFeather
        let fineWave = max(sin(u * Float.pi * 27 + v * 7.3), 0)
        let fineSquared = fineWave * fineWave
        let fineFourth = fineSquared * fineSquared
        let fine = fineFourth * fineFourth * fineSquared
        let mediumWave = max(sin(u * Float.pi * 11 - v * 3.7), 0)
        let mediumSquared = mediumWave * mediumWave
        let mediumFourth = mediumSquared * mediumSquared
        let medium = mediumFourth * mediumFourth
        let waviness = 0.72 + sin(v * .pi * 13 + u * 8.1) * 0.16
        let streakOpacity = 0.035 + fine * 0.30 + medium * 0.16
        let rawAlpha = edge * vertical * waviness * streakOpacity
        let alpha = min(max(rawAlpha, 0), 0.48)
        let tone = min(max(0.66 + fine * 0.20 + medium * 0.08, 0), 1)
        let offset = (row * width + column) * 4
        pixels[offset] = UInt8(tone * 220)
        pixels[offset + 1] = UInt8(tone * 232)
        pixels[offset + 2] = UInt8(tone * 240)
        pixels[offset + 3] = UInt8(alpha * 255)
      }
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData),
          let image = CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo(
              rawValue: CGImageAlphaInfo.last.rawValue
                | CGBitmapInfo.byteOrder32Big.rawValue
            ),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
          ) else {
      return nil
    }
    return try? TextureResource.generate(
      from: image,
      withName: "RegionalRainCurtain",
      options: TextureResource.CreateOptions(semantic: .color)
    )
  }()

  private final class CloudFogOverlayView: UIView {
    override class var layerClass: AnyClass { CAGradientLayer.self }

    private let upperVeil = CAGradientLayer()
    private let lowerVeil = CAGradientLayer()

    override init(frame: CGRect) {
      super.init(frame: frame)
      isUserInteractionEnabled = false
      backgroundColor = .clear
      if let gradient = layer as? CAGradientLayer {
        gradient.colors = [
          UIColor(red: 0.87, green: 0.90, blue: 0.92, alpha: 1).cgColor,
          UIColor(red: 0.98, green: 0.985, blue: 0.985, alpha: 1).cgColor,
          UIColor(red: 0.90, green: 0.93, blue: 0.95, alpha: 1).cgColor
        ]
        gradient.locations = [0, 0.52, 1]
        gradient.startPoint = CGPoint(x: 0, y: 0)
        gradient.endPoint = CGPoint(x: 1, y: 1)
      }

      configureVeil(
        upperVeil,
        colors: [
          UIColor(white: 1, alpha: 0).cgColor,
          UIColor(red: 0.98, green: 0.99, blue: 1, alpha: 0.48).cgColor,
          UIColor(white: 1, alpha: 0).cgColor
        ],
        start: CGPoint(x: 0.08, y: 0.18),
        end: CGPoint(x: 0.92, y: 0.74)
      )
      configureVeil(
        lowerVeil,
        colors: [
          UIColor(white: 0.72, alpha: 0).cgColor,
          UIColor(red: 0.78, green: 0.82, blue: 0.86, alpha: 0.34).cgColor,
          UIColor(white: 0.94, alpha: 0).cgColor
        ],
        start: CGPoint(x: 0.98, y: 0.42),
        end: CGPoint(x: 0.02, y: 0.88)
      )
      layer.addSublayer(upperVeil)
      layer.addSublayer(lowerVeil)
    }

    override func layoutSubviews() {
      super.layoutSubviews()
      upperVeil.frame = bounds.insetBy(dx: -bounds.width * 0.18, dy: -bounds.height * 0.08)
      lowerVeil.frame = bounds.insetBy(dx: -bounds.width * 0.12, dy: -bounds.height * 0.12)
    }

    private func configureVeil(
      _ gradient: CAGradientLayer,
      colors: [CGColor],
      start: CGPoint,
      end: CGPoint
    ) {
      gradient.type = .radial
      gradient.colors = colors
      gradient.locations = [0, 0.52, 1]
      gradient.startPoint = start
      gradient.endPoint = end
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
      fatalError("init(coder:) has not been implemented")
    }
  }

  final class Coordinator: NSObject, UIGestureRecognizerDelegate {
    private struct RainLayerAnimation {
      var entity: Entity
      var phase: Float
    }

    private let cameraYawBinding: Binding<Float>
    private let cameraDistanceBinding: Binding<Float>
    private let detailedMapBinding: Binding<Bool>
    private let cameraModeBinding: Binding<Regional3DCameraMode>
    private let localTerrainRequestBinding: Binding<Regional3DLocalTerrainRequest?>
    private let compositeCameraState: Regional3DCompositeCameraState
    weak var view: ARView?
    var root: AnchorEntity?
    var content = Entity()
    var camera: PerspectiveCamera?
    private weak var fogView: CloudFogOverlayView?
    var weatherRenderToken = ""
    var groundRenderToken = ""
    var resetToken = 0
    var zoomToken = 0
    var cameraHandoffID: UUID?
    var cameraMode: Regional3DCameraMode = .overview
    var target = SIMD3<Float>(0, 0.04, 0)
    var distance: Float = 3.25
    var yaw: Float = 0.56
    var pitch: Float = 0.56
    var flightFocus = SIMD2<Float>(0, -0.08)
    var cloudEntryAltitude: Float = 0.09
    var cloudDensitySampler: ((SIMD3<Float>) -> Float)?
    var verticalScaleMultiplier: Float = 1
    var orbitsFixedFocus = false
    private var automaticZoomDisplayLink: CADisplayLink?
    private var automaticZoomMotion = Regional3DFlightZoomMotion()
    private var automaticOrbitMotion = Regional3DFlightOrbitMotion()
    private var automaticZoomIsActive = false
    private var renderingIsSuspended = false
    private var rainDisplayLink: CADisplayLink?
    private var rainLayers: [RainLayerAnimation] = []
    private var cloudSurfaceEntities: [Entity] = []
    private var cloudVolumeEntities: [Entity] = []
    private var keepsCloudSurfacesVisibleInFlight = false
    private var usesShowcaseCamera = false
    private var rainFallDistance: Float = 0.05
    private var rainHorizontalDrift = SIMD2<Float>(repeating: 0)
    private var rainCyclesPerSecond: Float = 1
    var terrainRevision = ""
    var mapEntity: ModelEntity?
    var terrainEntity: ModelEntity?
    var localMapEntity: ModelEntity?
    var localTerrainEntity: ModelEntity?
    var localTerrainRevision = ""
    private var publicationGeneration = 0

    init(
      cameraYawBinding: Binding<Float>,
      cameraDistanceBinding: Binding<Float>,
      detailedMapBinding: Binding<Bool>,
      cameraModeBinding: Binding<Regional3DCameraMode>,
      localTerrainRequestBinding: Binding<Regional3DLocalTerrainRequest?>,
      compositeCameraState: Regional3DCompositeCameraState
    ) {
      self.cameraYawBinding = cameraYawBinding
      self.cameraDistanceBinding = cameraDistanceBinding
      self.detailedMapBinding = detailedMapBinding
      self.cameraModeBinding = cameraModeBinding
      self.localTerrainRequestBinding = localTerrainRequestBinding
      self.compositeCameraState = compositeCameraState
      super.init()
    }

    func install(in view: ARView) {
      self.view = view
      updateAtmosphereBackground()
      let root = AnchorEntity(world: .zero)
      root.addChild(content)

      let keyLight = DirectionalLight()
      keyLight.light = DirectionalLightComponent(color: .white, intensity: 820, isRealWorldProxy: false)
      keyLight.look(at: .zero, from: SIMD3<Float>(-2.6, 4.0, 2.0), relativeTo: nil)
      root.addChild(keyLight)

      let fillLight = DirectionalLight()
      fillLight.light = DirectionalLightComponent(
        color: UIColor(red: 0.66, green: 0.78, blue: 1.0, alpha: 1),
        intensity: 95,
        isRealWorldProxy: false
      )
      fillLight.look(at: .zero, from: SIMD3<Float>(2.4, 2.0, -2.0), relativeTo: nil)
      root.addChild(fillLight)

      let camera = PerspectiveCamera()
      camera.camera = PerspectiveCameraComponent(near: 0.004, far: 20, fieldOfViewInDegrees: 40)
      root.addChild(camera)
      self.camera = camera
      self.root = root
      view.scene.addAnchor(root)
      let fogView = CloudFogOverlayView(frame: view.bounds)
      fogView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      fogView.alpha = 0
      view.addSubview(fogView)
      self.fogView = fogView
      installGestures(in: view)
      installAutomaticZoom()
      installRainAnimation()
      updateCamera()
    }

    func dismantle() {
      publicationGeneration += 1
      automaticZoomDisplayLink?.invalidate()
      automaticZoomDisplayLink = nil
      rainDisplayLink?.invalidate()
      rainDisplayLink = nil
      rainLayers.removeAll()
      cloudSurfaceEntities.removeAll()
      cloudVolumeEntities.removeAll()
      cloudDensitySampler = nil
      fogView?.removeFromSuperview()
      fogView = nil
      for child in Array(content.children) {
        child.removeFromParent()
      }
      if let root {
        view?.scene.removeAnchor(root)
      }
      camera?.removeFromParent()
      camera = nil
      root = nil
      view = nil
      mapEntity = nil
      terrainEntity = nil
      terrainRevision = ""
      localMapEntity = nil
      localTerrainEntity = nil
      localTerrainRevision = ""
    }

    func resetCamera() {
      switch cameraMode {
      case .overview:
        target = SIMD3<Float>(0, 0.04, 0)
        distance = 3.25
        yaw = 0
        pitch = 0.56
        camera?.camera.fieldOfViewInDegrees = 40
      case .flight:
        target = SIMD3<Float>(flightFocus.x, 0.006, flightFocus.y)
        distance = usesShowcaseCamera ? 1.16 : 0.95
        yaw = 0.48
        pitch = usesShowcaseCamera ? 0.66 : 0.58
        camera?.camera.fieldOfViewInDegrees = 44
      case .cloud:
        target = SIMD3<Float>(
          flightFocus.x,
          max(cloudEntryAltitude - 0.060, 0.015),
          flightFocus.y
        )
        distance = 0.20
        yaw = 0.48
        // Keep the aircraft below the diagnosed cloud core while looking
        // gently down toward terrain. This puts cloud across the upper frame
        // and detailed ground below it, matching an aircraft-window view.
        pitch = 0.18
        camera?.camera.fieldOfViewInDegrees = 52
      }
      publishCameraState()
      publishMapDetailPreference()
      updateAutomaticZoomActivity(resetMotion: true)
      updateCamera()
    }

    func applyCameraHandoff(_ handoff: Regional3DHybridCameraHandoff) {
      cameraHandoffID = handoff.id
      cameraMode = .flight
      let focus = Regional3DMapDomain.position(
        latitude: handoff.coordinate.latitude,
        longitude: handoff.coordinate.longitude
      )
      flightFocus = focus
      target = SIMD3<Float>(focus.x, 0.006, focus.y)

      // Convert MapKit's physical camera distance into this renderer's map
      // units. The former fixed minimum of 3.25 always jumped back to a view
      // covering most of the western Pacific.
      let metersPerMapPoint = max(
        MKMetersPerMapPointAtLatitude(handoff.coordinate.latitude),
        0.000_001
      )
      let mapPointDistance = handoff.distance / metersPerMapPoint
      let normalizedDistance = mapPointDistance / Regional3DMapDomain.mapRect.width
      let inheritedWorldDistance = Float(normalizedDistance) * Regional3DMapDomain.planeWidth
      distance = min(max(inheritedWorldDistance * 1.08, 0.22), 1.15)
      yaw = Float(handoff.heading * .pi / 180)
      // MapKit pitch is measured away from top-down; this camera stores its
      // elevation above the horizon. Converting the convention preserves the
      // apparent angle at the renderer boundary.
      let mapKitPitch = Float(handoff.pitch) * .pi / 180
      pitch = min(max(.pi / 2 - mapKitPitch, 0.34), 1.08)
      camera?.camera.fieldOfViewInDegrees = 48
      orbitsFixedFocus = false
      updateAtmosphereBackground()
      publishCameraState()
      publishMapDetailPreference()
      updateAutomaticZoomActivity(resetMotion: true)
      updateCamera()
    }

    func setCameraMode(_ mode: Regional3DCameraMode) {
      guard cameraMode != mode else {
        updateAtmosphereBackground()
        updateCloudSurfaceVisibility()
        updateAutomaticZoomActivity()
        return
      }
      cameraMode = mode
      updateAtmosphereBackground()
      updateCloudSurfaceVisibility()
      resetCamera()
    }

    func updateAtmosphereBackground() {
      let color: UIColor = switch cameraMode {
      case .overview:
        UIColor(red: 0.035, green: 0.055, blue: 0.085, alpha: 1)
      case .flight:
        UIColor(red: 0.36, green: 0.48, blue: 0.58, alpha: 1)
      case .cloud:
        UIColor(red: 0.29, green: 0.34, blue: 0.39, alpha: 1)
      }
      view?.environment.background = .color(color)
    }

    func resetCloudSurfaces() {
      cloudSurfaceEntities.removeAll()
      cloudVolumeEntities.removeAll()
    }

    func setCloudSurfaceVisibilityPolicy(keepsVisibleInFlight: Bool) {
      // The showcase uses opaque solid cloud volume in flight. Keeping the
      // transparent satellite canopy there caused RealityKit depth artifacts.
      keepsCloudSurfacesVisibleInFlight = false
      usesShowcaseCamera = keepsVisibleInFlight
      updateCloudSurfaceVisibility()
    }

    func addCloudSurface(_ entity: Entity, to parent: Entity) {
      entity.isEnabled = cameraMode == .overview || keepsCloudSurfacesVisibleInFlight
      parent.addChild(entity)
      cloudSurfaceEntities.append(entity)
    }

    func addCloudVolume(_ entity: Entity, to parent: Entity) {
      entity.isEnabled = cameraMode != .overview
      parent.addChild(entity)
      cloudVolumeEntities.append(entity)
    }

    private func updateCloudSurfaceVisibility() {
      let isOverview = cameraMode == .overview
      for entity in cloudSurfaceEntities {
        entity.isEnabled = isOverview || keepsCloudSurfacesVisibleInFlight
      }
      for entity in cloudVolumeEntities {
        entity.isEnabled = !isOverview
      }
    }

    func updateWeatherField(
      focus: SIMD2<Float>,
      locksFocus: Bool,
      densitySampler: @escaping (SIMD3<Float>) -> Float
    ) {
      flightFocus = focus
      orbitsFixedFocus = locksFocus
      let scale = max(verticalScaleMultiplier, 1)
      cloudDensitySampler = { position in
        var sourcePosition = position
        sourcePosition.y /= scale
        return densitySampler(sourcePosition)
      }
      updateAutomaticZoomActivity()
      var bestDensity: Float = -1
      for altitudeIndex in 0...14 {
        let altitude = 0.025 + Float(altitudeIndex) * 0.018
        let density = densitySampler(SIMD3<Float>(focus.x, altitude, focus.y))
        if density > bestDensity {
          bestDensity = density
          cloudEntryAltitude = altitude * scale
        }
      }
      if cameraMode == .cloud {
        target = SIMD3<Float>(
          focus.x,
          max(cloudEntryAltitude - 0.060 * scale, 0.015),
          focus.y
        )
      }
      updateCamera()
    }

    private func installAutomaticZoom() {
      let displayLink = CADisplayLink(target: self, selector: #selector(advanceAutomaticZoom(_:)))
      displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 15, preferred: 12)
      displayLink.isPaused = true
      displayLink.add(to: .main, forMode: .common)
      automaticZoomDisplayLink = displayLink
    }

    private func installRainAnimation() {
      let displayLink = CADisplayLink(target: self, selector: #selector(advanceRain(_:)))
      displayLink.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 18, preferred: 15)
      displayLink.isPaused = true
      displayLink.add(to: .main, forMode: .common)
      rainDisplayLink = displayLink
    }

    func configureRainAnimation(
      entities: [Entity],
      horizontalDrift: SIMD2<Float>,
      fallDistance: Float,
      cyclesPerSecond: Float
    ) {
      let count = max(entities.count, 1)
      rainLayers = entities.enumerated().map { index, entity in
        RainLayerAnimation(entity: entity, phase: Float(index) / Float(count))
      }
      rainHorizontalDrift = horizontalDrift
      rainFallDistance = fallDistance
      rainCyclesPerSecond = cyclesPerSecond
      rainDisplayLink?.isPaused = renderingIsSuspended || entities.isEmpty
      if !renderingIsSuspended {
        advanceRain(at: CACurrentMediaTime())
      }
    }

    func setRenderingSuspended(_ suspended: Bool) {
      guard renderingIsSuspended != suspended else { return }
      renderingIsSuspended = suspended
      updateAutomaticZoomActivity()
      rainDisplayLink?.isPaused = suspended || rainLayers.isEmpty
      if !suspended {
        advanceRain(at: CACurrentMediaTime())
      }
    }

    @objc private func advanceRain(_ displayLink: CADisplayLink) {
      advanceRain(at: displayLink.timestamp)
    }

    private func advanceRain(at timestamp: CFTimeInterval) {
      guard !rainLayers.isEmpty else { return }
      let basePhase = Float(timestamp) * rainCyclesPerSecond
      for layer in rainLayers {
        let progress = (basePhase + layer.phase).truncatingRemainder(dividingBy: 1)
        let horizontal = rainHorizontalDrift * progress
        layer.entity.position = SIMD3<Float>(
          horizontal.x,
          -rainFallDistance * progress,
          horizontal.y
        )
      }
    }

    private func updateAutomaticZoomActivity(resetMotion: Bool = false) {
      let shouldRun = !renderingIsSuspended && cameraMode == .flight && orbitsFixedFocus
      if shouldRun, resetMotion || !automaticZoomIsActive {
        let timestamp = CACurrentMediaTime()
        automaticZoomMotion.reset(distance: distance, at: timestamp)
        automaticOrbitMotion.reset(at: timestamp)
        #if DEBUG
        print(String(
          format: "[ExtremeWeather][Regional3D] GPS flight orbit speed=%.3f rad/s",
          automaticOrbitMotion.angularVelocity
        ))
        #endif
      }
      automaticZoomIsActive = shouldRun
      automaticZoomDisplayLink?.isPaused = !shouldRun
    }

    @objc private func advanceAutomaticZoom(_ displayLink: CADisplayLink) {
      guard automaticZoomIsActive else { return }
      let yawDelta = automaticOrbitMotion.yawDelta(at: displayLink.timestamp)
      if yawDelta != 0 {
        yaw += yawDelta * (usesShowcaseCamera ? 0.42 : 1)
      }
      if usesShowcaseCamera {
        // A constant high-altitude glide preserves the full satellite-shaped
        // cloud field and avoids diving into the finite demo mesh.
        distance = 1.16
        pitch = 0.66
        updateCamera()
        return
      }
      let step = automaticZoomMotion.step(
        at: displayLink.timestamp,
        currentDistance: distance
      )
      let previousDistance = distance
      distance = step.distance
      if distance < previousDistance {
        let desiredPitch = flightApproachPitch(for: distance)
        pitch += (desiredPitch - pitch) * 0.045
      }
      #if DEBUG
      if let target = step.startedTarget, let duration = step.duration {
        print(String(
          format: "[ExtremeWeather][Regional3D] GPS flight zoom target=%.2f duration=%.1fs",
          target,
          duration
        ))
      }
      #endif
      updateCamera()
    }

    private func installGestures(in view: ARView) {
      let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
      pan.minimumNumberOfTouches = 1
      pan.maximumNumberOfTouches = 1
      pan.delegate = self
      view.addGestureRecognizer(pan)

      let tilt = UIPanGestureRecognizer(target: self, action: #selector(handleTilt(_:)))
      tilt.minimumNumberOfTouches = 2
      tilt.maximumNumberOfTouches = 2
      tilt.delegate = self
      view.addGestureRecognizer(tilt)

      let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
      pinch.delegate = self
      view.addGestureRecognizer(pinch)

      let rotation = UIRotationGestureRecognizer(target: self, action: #selector(handleRotation(_:)))
      rotation.delegate = self
      view.addGestureRecognizer(rotation)

      let reset = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
      reset.numberOfTapsRequired = 2
      reset.delegate = self
      view.addGestureRecognizer(reset)
    }

    @objc private func handlePan(_ recognizer: UIPanGestureRecognizer) {
      guard let view else { return }
      let translation = recognizer.translation(in: view)
      recognizer.setTranslation(.zero, in: view)
      if automaticZoomIsActive {
        automaticOrbitMotion.pause(at: CACurrentMediaTime(), duration: 3.5)
        if recognizer.state == .began {
          orbitsFixedFocus = false
          updateAutomaticZoomActivity()
        }
      }
      let scale = max(distance, cameraMode == .overview ? 1.0 : 0.42) * 0.00085
      let right = SIMD3<Float>(cos(yaw), 0, -sin(yaw))
      let forward = SIMD3<Float>(sin(yaw), 0, cos(yaw))
      target -= right * Float(translation.x) * scale
      target -= forward * Float(translation.y) * scale
      target.x = min(max(target.x, -Regional3DMapDomain.planeWidth * 0.44), Regional3DMapDomain.planeWidth * 0.44)
      target.z = min(max(target.z, -Regional3DMapDomain.planeDepth * 0.44), Regional3DMapDomain.planeDepth * 0.44)
      if recognizer.state == .ended || recognizer.state == .cancelled {
        publishMapDetailPreference()
      }
      updateCamera()
    }

    @objc private func handleTilt(_ recognizer: UIPanGestureRecognizer) {
      guard let view else { return }
      let translation = recognizer.translation(in: view)
      recognizer.setTranslation(.zero, in: view)
      if automaticZoomIsActive {
        automaticOrbitMotion.pause(at: CACurrentMediaTime(), duration: 3.5)
      }
      yaw -= Float(translation.x) * 0.0032
      let minimumPitch: Float = switch cameraMode {
      case .overview: 0.20
      case .flight: -0.12
      case .cloud: -0.12
      }
      let maximumPitch: Float = cameraMode == .overview ? 1.22 : 1.16
      pitch = min(
        max(pitch - Float(translation.y) * 0.0035, minimumPitch),
        maximumPitch
      )
      if recognizer.state == .ended || recognizer.state == .cancelled {
        publishCameraState()
      }
      updateCamera()
    }

    @objc private func handlePinch(_ recognizer: UIPinchGestureRecognizer) {
      let minimumDistance: Float = cameraMode == .overview ? 1.35 : 0.12
      let maximumDistance: Float = cameraMode == .overview ? 5.8 : 2.4
      let previousDistance = distance
      distance = min(max(distance / Float(recognizer.scale), minimumDistance), maximumDistance)
      adaptFlightPitchForApproach(previousDistance: previousDistance)
      recognizer.scale = 1
      if recognizer.state == .ended || recognizer.state == .cancelled {
        publishCameraState()
        publishMapDetailPreference()
      }
      if automaticZoomIsActive {
        let timestamp = CACurrentMediaTime()
        automaticZoomMotion.reset(
          distance: distance,
          at: timestamp,
          delay: 3.5
        )
        automaticOrbitMotion.pause(at: timestamp, duration: 3.5)
      }
      updateCamera()
    }

    @objc private func handleRotation(_ recognizer: UIRotationGestureRecognizer) {
      if automaticZoomIsActive {
        automaticOrbitMotion.pause(at: CACurrentMediaTime(), duration: 3.5)
      }
      yaw -= Float(recognizer.rotation)
      recognizer.rotation = 0
      if recognizer.state == .ended || recognizer.state == .cancelled {
        publishCameraState()
      }
      updateCamera()
    }

    @objc private func handleDoubleTap(_ recognizer: UITapGestureRecognizer) {
      resetCamera()
    }

    func applyZoom(direction: Float) {
      let minimumDistance: Float = cameraMode == .overview ? 1.35 : 0.12
      let maximumDistance: Float = cameraMode == .overview ? 5.8 : 2.4
      let factor: Float = direction > 0 ? 0.78 : 1.28
      let previousDistance = distance
      distance = min(max(distance * factor, minimumDistance), maximumDistance)
      adaptFlightPitchForApproach(previousDistance: previousDistance)
      publishCameraState()
      publishMapDetailPreference()
      updateCamera()
    }

    private func adaptFlightPitchForApproach(previousDistance: Float) {
      guard cameraMode == .flight, distance < previousDistance else { return }
      // Descend from the high overview toward a low, flight-simulator-like
      // sightline. At the public zoom limit the camera sits just below the
      // model cloud base, so the upper frame shows a ceiling rather than a
      // second white weather map painted over the ground.
      pitch = min(pitch, flightApproachPitch(for: distance))
    }

    private func flightApproachPitch(for distance: Float) -> Float {
      min(max(
        -0.08 + max(distance - 0.12, 0) * 0.85,
        -0.08
      ), 0.48)
    }

    private func publishMapDetailPreference() {
      let shouldUseDetail = cameraMode != .overview || distance < 2.25
      let shouldLoadLocalSurface = cameraMode == .cloud
        || (cameraMode == .flight && distance <= 0.42)
      let request: Regional3DLocalTerrainRequest?
      if shouldUseDetail, shouldLoadLocalSurface {
        let coordinate = Regional3DMapDomain.coordinate(position: SIMD2<Float>(target.x, target.z))
        // Keep the continuous 2560px-class regional image throughout the
        // high-altitude part of flight. The local Apple snapshot has different
        // seasonal/ocean color and reads as a dark rectangle when its complete
        // footprint is visible. Load it only after the camera is close enough
        // that its broad feather lies mostly outside the viewport.
        let detailLevel: Regional3DLocalTerrainDetailLevel = distance < 0.08
          ? .close
          : .regional
        request = Regional3DLocalTerrainRequest(
          latitude: coordinate.latitude,
          longitude: coordinate.longitude,
          detailLevel: detailLevel
        )
      } else {
        request = nil
      }
      // UIViewRepresentable can call this while SwiftUI is evaluating
      // makeUIView/updateUIView. Publishing a Binding synchronously from that
      // pass re-enters AttributeGraph and can abort the host view. Commit the
      // camera-derived state on the next main-loop turn instead.
      let generation = publicationGeneration
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        guard self.publicationGeneration == generation else { return }
        if self.detailedMapBinding.wrappedValue != shouldUseDetail {
          self.detailedMapBinding.wrappedValue = shouldUseDetail
        }
        if self.localTerrainRequestBinding.wrappedValue != request {
          self.localTerrainRequestBinding.wrappedValue = request
        }
      }
    }

    private func publishCameraState() {
      let publishedYaw = yaw
      let publishedDistance = distance
      let generation = publicationGeneration
      DispatchQueue.main.async { [weak self] in
        guard let self else { return }
        guard self.publicationGeneration == generation else { return }
        if self.cameraYawBinding.wrappedValue != publishedYaw {
          self.cameraYawBinding.wrappedValue = publishedYaw
        }
        if self.cameraDistanceBinding.wrappedValue != publishedDistance {
          self.cameraDistanceBinding.wrappedValue = publishedDistance
        }
      }
    }

    private func updateCamera() {
      guard let camera else { return }
      let horizontal = cos(pitch) * distance
      let position = target + SIMD3<Float>(
        sin(yaw) * horizontal,
        sin(pitch) * distance,
        cos(yaw) * horizontal
      )
      camera.look(at: target, from: position, relativeTo: nil)
      let forward = simd_normalize(target - position)
      let worldUp = SIMD3<Float>(0, 1, 0)
      var right = simd_cross(forward, worldUp)
      if simd_length_squared(right) < 0.000_001 {
        right = SIMD3<Float>(1, 0, 0)
      } else {
        right = simd_normalize(right)
      }
      let up = simd_normalize(simd_cross(right, forward))
      let fovRadians = camera.camera.fieldOfViewInDegrees * .pi / 180
      compositeCameraState.publish(
        position: position,
        forward: forward,
        right: right,
        up: up,
        fovScale: tan(fovRadians * 0.5),
        distance: distance
      )
      updateFog(at: position)
    }

    private func updateFog(at position: SIMD3<Float>) {
      guard cameraMode != .overview,
            let density = cloudDensitySampler?(position) else {
        fogView?.alpha = 0
        return
      }
      let normalized = min(max((density - 0.08) / 0.64, 0), 1)
      let eased = normalized * normalized * (3 - 2 * normalized)
      let maximumOpacity: Float = cameraMode == .cloud ? 0.92 : 0.68
      fogView?.alpha = CGFloat(eased * maximumOpacity)
    }

    func gestureRecognizer(
      _ gestureRecognizer: UIGestureRecognizer,
      shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
    ) -> Bool {
      let isPinchRotationPair =
        (gestureRecognizer is UIPinchGestureRecognizer
          && otherGestureRecognizer is UIRotationGestureRecognizer)
        || (gestureRecognizer is UIRotationGestureRecognizer
          && otherGestureRecognizer is UIPinchGestureRecognizer)
      return isPinchRotationPair
    }
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(
      cameraYawBinding: $cameraYaw,
      cameraDistanceBinding: $cameraDistance,
      detailedMapBinding: $prefersDetailedMap,
      cameraModeBinding: $cameraMode,
      localTerrainRequestBinding: $localTerrainRequest,
      compositeCameraState: compositeCameraState
    )
  }

  func makeUIView(context: Context) -> Regional3DRealityKitContainerView {
    let view = ARView(frame: .zero, cameraMode: .nonAR, automaticallyConfigureSession: false)
    view.environment.background = .color(UIColor(red: 0.035, green: 0.055, blue: 0.085, alpha: 1))
    view.renderOptions.insert(.disableCameraGrain)
    view.renderOptions.insert(.disableMotionBlur)
    view.renderOptions.insert(.disableDepthOfField)
    view.renderOptions.insert(.disableHDR)
    view.renderOptions.insert(.disableGroundingShadows)
    view.renderOptions.insert(.disableAREnvironmentLighting)
    context.coordinator.install(in: view)
    context.coordinator.cameraMode = cameraMode
    context.coordinator.updateAtmosphereBackground()
    context.coordinator.resetCamera()
    if let cameraHandoff {
      context.coordinator.applyCameraHandoff(cameraHandoff)
    }
    updateGroundContent(coordinator: context.coordinator)
    updateWeatherContent(coordinator: context.coordinator)
    context.coordinator.resetToken = cameraResetToken
    context.coordinator.zoomToken = cameraZoomCommand
    let container = Regional3DRealityKitContainerView(
      arView: view,
      renderScale: realityKitRenderScale
    )
    container.setRenderingSuspended(isRenderingSuspended)
    context.coordinator.setRenderingSuspended(isRenderingSuspended)
    return container
  }

  func updateUIView(_ uiView: Regional3DRealityKitContainerView, context: Context) {
    uiView.setRenderingSuspended(isRenderingSuspended)
    context.coordinator.setRenderingSuspended(isRenderingSuspended)
    guard !isRenderingSuspended else { return }
    uiView.updateRenderScale(realityKitRenderScale)
    if context.coordinator.groundRenderToken != groundRenderToken {
      updateGroundContent(coordinator: context.coordinator)
    }
    if context.coordinator.weatherRenderToken != weatherRenderToken {
      updateWeatherContent(coordinator: context.coordinator)
    }
    context.coordinator.setCameraMode(cameraMode)
    if let cameraHandoff,
       context.coordinator.cameraHandoffID != cameraHandoff.id {
      context.coordinator.applyCameraHandoff(cameraHandoff)
    }
    if context.coordinator.resetToken != cameraResetToken {
      context.coordinator.resetToken = cameraResetToken
      context.coordinator.resetCamera()
    }
    if context.coordinator.zoomToken != cameraZoomCommand {
      context.coordinator.zoomToken = cameraZoomCommand
      context.coordinator.applyZoom(direction: cameraZoomDirection)
    }
  }

  private var realityKitRenderScale: CGFloat {
    let tier = DevicePerformanceProfile.current.tier
    let isOverview = cameraMode == .overview
    var resolutionScale: CGFloat = switch quality {
    case .light:
      isOverview ? 0.48 : (tier == .constrained ? 0.32 : 0.34)
    case .automatic:
      switch tier {
      case .constrained: isOverview ? 0.48 : 0.32
      case .balanced: isOverview ? 0.62 : 0.34
      case .high: isOverview ? 0.74 : 0.44
      }
    case .detailed:
      switch tier {
      case .constrained: isOverview ? 0.58 : 0.40
      case .balanced: isOverview ? 0.74 : 0.48
      case .high: isOverview ? 0.86 : 0.58
      }
    }
    let processInfo = ProcessInfo.processInfo
    if processInfo.isLowPowerModeEnabled
        || processInfo.thermalState == .serious
        || processInfo.thermalState == .critical {
      resolutionScale *= 0.82
    }
    return min(max(resolutionScale, 0.32), 1.0)
  }

  static func dismantleUIView(
    _ uiView: Regional3DRealityKitContainerView,
    coordinator: Coordinator
  ) {
    coordinator.dismantle()
  }

  private var weatherRenderToken: String {
    [
      String(frame.forecastHour),
      frame.cloudLayerMode.rawValue,
      String(frame.validTime.timeIntervalSince1970),
      "\(frame.width)x\(frame.height)",
      frame.verticalCloudFields == nil ? "no-vertical" : "vertical",
      quality.rawValue,
      showsClouds ? "cloud" : "no-cloud",
      showsObservation ? "observation" : "no-observation",
      showsPrecipitation ? "rain" : "no-rain",
      showsOrographicInfluence ? "orographic" : "no-orographic",
      showsWinterSnowCloudDiagnosis ? "winter-snow-cloud" : "no-winter-snow-cloud",
      isDemoWeather ? "demo-weather" : "live-weather",
      String(format: "nowcast-%.3f", nowcastObservationWeight),
      verticalScale.rawValue,
      preferredFlightCoordinate.map { "\($0.latitude),\($0.longitude)" } ?? "no-flight-coordinate",
      showsPreferredFlightMarker ? "flight-marker" : "no-flight-marker",
      cycloneFocus.map { "\($0.latitude),\($0.longitude),\($0.isOfficial)" } ?? "no-cyclone",
      observation.map { String($0.validTime.timeIntervalSince1970) } ?? "no-ir",
      terrainGrid?.revision ?? "no-terrain"
    ].joined(separator: "|")
  }

  private var groundRenderToken: String {
    [
      mapImage.map { "map-\(ObjectIdentifier($0).hashValue)" } ?? "no-map",
      terrainGrid?.revision ?? "no-terrain",
      localSurface.map {
        "\($0.revision)|image-\(ObjectIdentifier($0.mapImage).hashValue)"
      } ?? "no-local-surface"
    ].joined(separator: "|")
  }

  private func updateGroundContent(coordinator: Coordinator) {
    let baseTexture = makeTexture(image: mapImage, name: "WesternPacificGroundSnapshot")

    coordinator.mapEntity?.removeFromParent()
    coordinator.mapEntity = nil
    if let mapMesh = makeMapMesh(excluding: terrainGrid) {
      let map = ModelEntity(mesh: mapMesh, materials: [makeMapMaterial(texture: baseTexture)])
      map.name = "RegionalBaseMap"
      // When relief is available the map mesh contains only the area outside
      // its rectangle, so both surfaces must meet at exactly the same height.
      // Keeping a complete flat land map underneath raised terrain produced
      // the visible second coastline reported in oblique RealityKit views.
      map.position.y = terrainGrid == nil ? -0.006 : 0.001
      coordinator.content.addChild(map)
      coordinator.mapEntity = map
    }

    if let terrainGrid {
      let regionalMeshRevision = [
        "unified-surface-v2",
        terrainGrid.revision
      ].joined(separator: "|")
      if coordinator.terrainRevision != regionalMeshRevision || coordinator.terrainEntity == nil {
        coordinator.terrainEntity?.removeFromParent()
        coordinator.terrainEntity = nil
        if let terrainMesh = makeTerrainMesh(
          grid: terrainGrid,
          excludingLocalGrid: nil
        ) {
          let terrain = ModelEntity(
            mesh: terrainMesh,
            materials: [makeTerrainMaterial(texture: baseTexture)]
          )
          terrain.name = "RegionalGSITerrain"
          terrain.position.y = 0.001
          coordinator.terrainEntity = terrain
          coordinator.terrainRevision = regionalMeshRevision
        }
      } else {
        coordinator.terrainEntity?.model?.materials = [makeTerrainMaterial(texture: baseTexture)]
      }
      if let terrain = coordinator.terrainEntity, terrain.parent == nil {
        coordinator.content.addChild(terrain)
      }
    } else {
      coordinator.terrainEntity?.removeFromParent()
      coordinator.terrainEntity = nil
      coordinator.terrainRevision = ""
    }

    coordinator.localMapEntity?.removeFromParent()
    coordinator.localMapEntity = nil
    if let localSurface,
       let localTexture = makeTexture(
        image: localSurface.mapImage,
        name: "LocalAppleHybrid-\(localSurface.request.cacheKey)"
      ) {
      if coordinator.localTerrainRevision != localSurface.revision
          || coordinator.localTerrainEntity == nil {
        coordinator.localTerrainEntity?.removeFromParent()
        coordinator.localTerrainEntity = nil
        let localTerrainMesh = if let localTerrainGrid = localSurface.terrainGrid {
          makeLocalTerrainMesh(
            grid: localTerrainGrid,
            referenceGrid: terrainGrid
          )
        } else {
          makeLocalTerrainOverlayMesh(
            request: localSurface.request,
            referenceGrid: terrainGrid
          )
        }
        if let localTerrainMesh {
          let terrain = ModelEntity(
            mesh: localTerrainMesh,
            materials: [makeLocalTerrainMaterial(texture: localTexture)]
          )
          terrain.name = "RegionalLocalAppleImagery"
          // The wide mesh remains continuous underneath. A tiny lift plus the
          // feathered image edge prevents z-fighting without reopening the
          // rectangular coastline gaps caused by cutting the regional mesh.
          // Depth precision becomes coarse at a flight-level camera. Keep the
          // imagery far enough above the identical relief mesh to avoid it
          // losing the depth test to the soft overview surface; the feathered
          // border hides this sub-pixel separation at the patch perimeter.
          terrain.position.y = 0.001_080
          coordinator.localTerrainEntity = terrain
          coordinator.localTerrainRevision = localSurface.revision
        }
      } else {
        coordinator.localTerrainEntity?.model?.materials = [
          makeLocalTerrainMaterial(texture: localTexture)
        ]
      }
      if let terrain = coordinator.localTerrainEntity, terrain.parent == nil {
        coordinator.content.addChild(terrain)
      }
    } else {
      coordinator.localTerrainEntity?.removeFromParent()
      coordinator.localTerrainEntity = nil
      coordinator.localTerrainRevision = ""
    }
    coordinator.groundRenderToken = groundRenderToken
  }

  private func updateWeatherContent(coordinator: Coordinator) {
    // The severe-weather showcase keeps the satellite-distribution canopy
    // visible during flight while adding close-range cloud volume. The canopy
    // has zero displacement, so this does not restore the former dust pillars.
    coordinator.setCloudSurfaceVisibilityPolicy(keepsVisibleInFlight: isDemoWeather)
    coordinator.configureRainAnimation(
      entities: [],
      horizontalDrift: .zero,
      fallDistance: 0,
      cyclesPerSecond: 0
    )
    coordinator.resetCloudSurfaces()
    for child in Array(coordinator.content.children) {
      if let map = coordinator.mapEntity, child === map { continue }
      if let terrain = coordinator.terrainEntity, child === terrain { continue }
      if let map = coordinator.localMapEntity, child === map { continue }
      if let terrain = coordinator.localTerrainEntity, child === terrain { continue }
      child.removeFromParent()
    }
    if showsOrographicInfluence,
       let influenceMesh = makeOrographicInfluenceMesh() {
      var material = UnlitMaterial(
        color: UIColor(red: 0.12, green: 0.92, blue: 1.0, alpha: 0.78)
      )
      material.blending = .transparent(opacity: 0.82)
      let influence = ModelEntity(mesh: influenceMesh, materials: [material])
      influence.name = "RegionalOrographicInfluenceEstimate"
      coordinator.content.addChild(influence)
    }
    if showsWinterSnowCloudDiagnosis {
      let meshes = makeWinterSnowCloudDiagnosisMeshes()
      if let potentialMesh = meshes.potential {
        var material = UnlitMaterial(
          color: UIColor(red: 0.34, green: 0.90, blue: 1.0, alpha: 0.28)
        )
        material.blending = .transparent(opacity: 0.34)
        let potential = ModelEntity(mesh: potentialMesh, materials: [material])
        potential.name = "RegionalWinterSnowCloudPotential"
        coordinator.content.addChild(potential)
      }
      if let coreMesh = meshes.core {
        var material = UnlitMaterial(
          color: UIColor(red: 0.94, green: 0.99, blue: 1.0, alpha: 0.46)
        )
        material.blending = .transparent(opacity: 0.52)
        let core = ModelEntity(mesh: coreMesh, materials: [material])
        core.name = "RegionalWinterSnowCloudCore"
        coordinator.content.addChild(core)
      }
    }
    let activeObservation = showsObservation && frame.forecastHour == 0 ? observation : nil
    let renderedCycloneFocus = refinedCycloneFocus(observation: activeObservation) ?? cycloneFocus
    if let cyclone = renderedCycloneFocus {
      let material = UnlitMaterial(color: UIColor(red: 1.0, green: 0.66, blue: 0.08, alpha: 0.94))
      if let markerMesh = makeCycloneMarkerMesh(candidate: cyclone) {
        coordinator.content.addChild(ModelEntity(mesh: markerMesh, materials: [material]))
      }
      if !isDemoWeather, let beaconMesh = makeCycloneBeaconMesh(candidate: cyclone) {
        coordinator.content.addChild(ModelEntity(mesh: beaconMesh, materials: [material]))
      }
    }
    if showsPreferredFlightMarker,
       let preferredFlightCoordinate,
       let markerMesh = makeCurrentLocationMarkerMesh(coordinate: preferredFlightCoordinate) {
      coordinator.content.addChild(ModelEntity(
        mesh: markerMesh,
        materials: [UnlitMaterial(color: UIColor(red: 0.10, green: 0.86, blue: 1.0, alpha: 0.96))]
      ))
    }

    let atmosphere = Entity()
    atmosphere.scale = SIMD3<Float>(1, verticalScale.multiplier, 1)
    coordinator.content.addChild(atmosphere)
    coordinator.verticalScaleMultiplier = verticalScale.multiplier

    coordinator.updateWeatherField(
      focus: makeFlightFocus(
        observation: activeObservation,
        preferredCycloneFocus: renderedCycloneFocus,
        preferredCoordinate: preferredFlightCoordinate
      ),
      locksFocus: preferredFlightCoordinate != nil,
      densitySampler: makeCloudDensitySampler(observation: activeObservation)
    )
    let canopyWind = layerWeightedCanopyWind()
    if showsClouds, frame.cloudLayerMode == .totalOnly {
      let totalCloud = smoothCloudValues(
        frame.totalCloud,
        width: frame.width,
        height: frame.height
      )
      let canopyCloud = nowcastAnchoredCanopy(forecastCanopyMask(
        totalCloud,
        width: frame.width,
        height: frame.height,
        seed: 131
      ))
      let opticalCloud = totalCloudOpticalProminence(totalCloud)
      if let mesh = makeCloudCanopyMesh(
        values: canopyCloud,
        gridWidth: frame.width,
        gridHeight: frame.height,
        latitudeForRow: { frame.latitude(forRow: $0) },
        longitudeForColumn: { frame.longitude(forColumn: $0) },
        baseHeight: 0.028,
        // Keep overview cloud geometry planar on mobile GPUs. Brightness is
        // still expressed by the material; displaced vertices produced thin
        // dust-like columns while the camera moved.
        lift: 0,
        seed: 131,
        threshold: 0.22,
        windU: canopyWind?.u,
        windV: canopyWind?.v,
        textureName: "RegionalTotalCloudCanopy"
      ) {
        let cloudSurface = ModelEntity(
          mesh: mesh,
          materials: [makeCloudCanopyMaterial(
            values: canopyCloud,
            // Use the same visible-canopy signal for geometry and horizontal
            // occupancy. Raw TCDC is grid-cell coverage, not the optical
            // footprint of an opaque surface; using it here made RealityKit
            // much cloudier than the Metal volume for the same frame.
            coverageValues: canopyCloud,
            opticalProminenceValues: opticalCloud,
            width: frame.width,
            height: frame.height,
            color: SIMD3<Float>(0.96, 0.97, 0.98),
            threshold: 0.22,
            opacity: forecastCanopyOpacity,
            windU: canopyWind?.u,
            windV: canopyWind?.v,
            textureName: "RegionalTotalCloudCanopy"
          )]
        )
        coordinator.addCloudSurface(cloudSurface, to: atmosphere)
        addCloudUnderside(
          values: canopyCloud,
          coverageValues: canopyCloud,
          opticalProminenceValues: opticalCloud,
          threshold: 0.22,
          seed: 132,
          windU: canopyWind?.u,
          windV: canopyWind?.v,
          atmosphere: atmosphere,
          coordinator: coordinator,
          textureName: "RegionalTotalCloudUnderside"
        )
        addFlightCloudVolume(
          values: canopyCloud,
          seed: 137,
          atmosphere: atmosphere,
          coordinator: coordinator
        )
      }

      let convectiveCloud = convectiveCanopyMask(inferredConvectiveCloud(
        totalCloud: totalCloud,
        precipitation: frame.precipitationMMH,
        width: frame.width,
        height: frame.height
      ))
      if let mesh = makeCloudCanopyMesh(
        values: convectiveCloud,
        gridWidth: frame.width,
        gridHeight: frame.height,
        latitudeForRow: { frame.latitude(forRow: $0) },
        longitudeForColumn: { frame.longitude(forColumn: $0) },
        baseHeight: 0.034,
        lift: 0,
        seed: 197,
        threshold: 0.24,
        textureName: "RegionalTotalConvectiveCanopy"
      ) {
        let convectiveSurface = ModelEntity(
          mesh: mesh,
          materials: [makeCloudCanopyMaterial(
            values: convectiveCloud,
            width: frame.width,
            height: frame.height,
            color: SIMD3<Float>(0.97, 0.98, 0.99),
            threshold: 0.24,
            opacity: 0.86,
            textureName: "RegionalTotalConvectiveCanopy"
          )]
        )
        if !isDemoWeather {
          coordinator.addCloudSurface(convectiveSurface, to: atmosphere)
        }
      }
    } else if showsClouds {
      let cloudTopSignal = combinedCloudTopCanopy(
        total: frame.totalCloud,
        low: frame.lowCloud,
        middle: frame.middleCloud,
        high: frame.highCloud
      )
      let totalCloud = smoothCloudValues(
        cloudTopSignal,
        width: frame.width,
        height: frame.height
      )
      let opticalCloud = smoothCloudValues(
        layeredCloudOpticalProminence(
          total: frame.totalCloud,
          low: frame.lowCloud,
          middle: frame.middleCloud,
          high: frame.highCloud
        ),
        width: frame.width,
        height: frame.height
      )
      let canopyThreshold: Float = isDemoWeather ? 0.12 : 0.22
      let canopyCloud = isDemoWeather
        ? totalCloud.map { min(max($0, 0), 1) }
        : nowcastAnchoredCanopy(forecastCanopyMask(
          totalCloud,
          width: frame.width,
          height: frame.height,
          seed: 5
        ))
      if let mesh = makeCloudCanopyMesh(
        values: canopyCloud,
        gridWidth: frame.width,
        gridHeight: frame.height,
        latitudeForRow: { frame.latitude(forRow: $0) },
        longitudeForColumn: { frame.longitude(forColumn: $0) },
        baseHeight: 0.028,
        lift: 0,
        seed: 5,
        threshold: canopyThreshold,
        windU: canopyWind?.u,
        windV: canopyWind?.v,
        textureName: "RegionalLayerCloudCanopy"
      ) {
        let cloudSurface = ModelEntity(
          mesh: mesh,
          materials: [makeCloudCanopyMaterial(
            values: canopyCloud,
            // Keep the material footprint in the same visible-cloud domain
            // as the mesh instead of restoring raw total-cloud coverage.
            coverageValues: canopyCloud,
            opticalProminenceValues: opticalCloud,
            width: frame.width,
            height: frame.height,
            color: SIMD3<Float>(0.96, 0.97, 0.98),
            threshold: canopyThreshold,
            opacity: isDemoWeather ? 1.0 : forecastCanopyOpacity,
            windU: canopyWind?.u,
            windV: canopyWind?.v,
            textureName: "RegionalLayerCloudCanopy"
          )]
        )
        coordinator.addCloudSurface(cloudSurface, to: atmosphere)
        addCloudUnderside(
          values: canopyCloud,
          coverageValues: canopyCloud,
          opticalProminenceValues: opticalCloud,
          threshold: canopyThreshold,
          seed: 6,
          windU: canopyWind?.u,
          windV: canopyWind?.v,
          atmosphere: atmosphere,
          coordinator: coordinator,
          textureName: "RegionalLayerCloudUnderside"
        )
        addFlightCloudVolume(
          values: canopyCloud,
          seed: 17,
          atmosphere: atmosphere,
          coordinator: coordinator
        )
      }
      let convectiveCloud = convectiveCanopyMask(inferredConvectiveCloud(
        totalCloud: totalCloud,
        precipitation: frame.precipitationMMH,
        width: frame.width,
        height: frame.height
      ))
      if let mesh = makeCloudCanopyMesh(
        values: convectiveCloud,
        gridWidth: frame.width,
        gridHeight: frame.height,
        latitudeForRow: { frame.latitude(forRow: $0) },
        longitudeForColumn: { frame.longitude(forColumn: $0) },
        baseHeight: 0.034,
        lift: 0,
        seed: 211,
        threshold: 0.24,
        textureName: "RegionalLayerConvectiveCanopy"
      ) {
        let convectiveSurface = ModelEntity(
          mesh: mesh,
          materials: [makeCloudCanopyMaterial(
            values: convectiveCloud,
            width: frame.width,
            height: frame.height,
            color: SIMD3<Float>(0.98, 0.98, 0.97),
            threshold: 0.24,
            opacity: 0.88,
            textureName: "RegionalLayerConvectiveCanopy"
          )]
        )
        if !isDemoWeather {
          coordinator.addCloudSurface(convectiveSurface, to: atmosphere)
        }
      }
    }

    if showsPrecipitation {
      if let curtainMesh = makePrecipitationCurtainMesh(),
         let curtainMaterial = makeRainCurtainMaterial() {
        let curtain = ModelEntity(mesh: curtainMesh, materials: [curtainMaterial])
        curtain.name = "RegionalPrecipitationCurtain"
        atmosphere.addChild(curtain)
      }
      if let rainMaterial = makeRainMaterial() {
        // Two offset layers keep the fine streak field continuous when one
        // layer wraps. The softly textured curtain behind them supplies the
        // broad rain shaft visible from a flight-level camera.
        let layerCount = 2
        var rainEntities: [Entity] = []
        for layerIndex in 0..<layerCount {
          let phase = Float(layerIndex) / Float(layerCount)
          guard let rainMesh = makePrecipitationMesh(phase: phase) else { continue }
          let rainEntity = ModelEntity(mesh: rainMesh, materials: [rainMaterial])
          atmosphere.addChild(rainEntity)
          rainEntities.append(rainEntity)
        }
        let animation = precipitationAnimationMetrics()
        coordinator.configureRainAnimation(
          entities: rainEntities,
          horizontalDrift: animation.horizontalDrift,
          fallDistance: animation.fallDistance,
          cyclesPerSecond: animation.cyclesPerSecond
        )
      }
    }
    coordinator.weatherRenderToken = weatherRenderToken
  }

  private func addCloudUnderside(
    values: [Float],
    coverageValues: [Float],
    opticalProminenceValues: [Float],
    threshold: Float,
    seed: UInt32,
    windU: [Float]?,
    windV: [Float]?,
    atmosphere: Entity,
    coordinator: Coordinator,
    textureName: String
  ) {
    guard !isDemoWeather else { return }
    guard let mesh = makeCloudCanopyMesh(
      values: values,
      gridWidth: frame.width,
      gridHeight: frame.height,
      latitudeForRow: { frame.latitude(forRow: $0) },
      longitudeForColumn: { frame.longitude(forColumn: $0) },
      baseHeight: 0.022,
      lift: 0,
      seed: seed,
      threshold: threshold,
      windU: windU,
      windV: windV,
      textureName: textureName
    ) else { return }
    let underside = ModelEntity(
      mesh: mesh,
      materials: [makeCloudCanopyMaterial(
        values: values,
        coverageValues: coverageValues,
        opticalProminenceValues: opticalProminenceValues,
        width: frame.width,
        height: frame.height,
        color: SIMD3<Float>(0.52, 0.55, 0.59),
        threshold: threshold,
        opacity: isDemoWeather ? 0.30 : 0.62,
        windU: windU,
        windV: windV,
        textureName: textureName
      )]
    )
    coordinator.addCloudSurface(underside, to: atmosphere)
  }

  private func addFlightCloudVolume(
    values: [Float],
    seed: UInt32,
    atmosphere: Entity,
    coordinator: Coordinator
  ) {
    if isDemoWeather,
       let mesh = makeCloudCanopyMesh(
        values: values,
        gridWidth: frame.width,
        gridHeight: frame.height,
        latitudeForRow: { frame.latitude(forRow: $0) },
        longitudeForColumn: { frame.longitude(forColumn: $0) },
        baseHeight: 0.022,
        lift: 0.09,
        seed: seed,
        threshold: 0.12,
        textureName: "RegionalShowcaseHeightmapCloud"
       ) {
      let material = makeCloudCanopyMaterial(
        values: values,
        coverageValues: values,
        opticalProminenceValues: values,
        width: frame.width,
        height: frame.height,
        color: SIMD3<Float>(0.98, 0.985, 0.995),
        threshold: 0.12,
        opacity: 0.98,
        textureName: "RegionalShowcaseHeightmapCloud"
      )
      let volume = ModelEntity(mesh: mesh, materials: [material])
      volume.name = "RegionalShowcaseHeightmapCloudVolume"
      coordinator.addCloudVolume(volume, to: atmosphere)
      return
    }
    guard let mesh = makeDenseCloudMesh(
      values: values,
      gridWidth: frame.width,
      gridHeight: frame.height,
      latitudeForRow: { frame.latitude(forRow: $0) },
      longitudeForColumn: { frame.longitude(forColumn: $0) },
      baseHeight: 0.020,
      lift: 0.022,
      seed: seed,
      densityScale: isDemoWeather ? 1.35 : 1.12,
      altitudeSignalScale: 0.22,
      heightAspect: 1.10,
      horizontalScale: 1.36
    ) else { return }
    let volume = ModelEntity(
      mesh: mesh,
      materials: [makeDenseCloudMaterial(
        color: isDemoWeather
          ? SIMD3<Float>(0.86, 0.88, 0.91)
          : SIMD3<Float>(0.53, 0.56, 0.60),
        opacity: isDemoWeather ? 0.90 : 0.84
      )]
    )
    volume.name = "RegionalFlightCloudVolume"
    coordinator.addCloudVolume(volume, to: atmosphere)
  }

  private func makeFlightFocus(
    observation: RegionalHimawariObservation?,
    preferredCycloneFocus: RegionalTropicalCycloneCandidate?,
    preferredCoordinate: CLLocationCoordinate2D?
  ) -> SIMD2<Float> {
    let defaultFocus = Regional3DMapDomain.position(latitude: 35.5, longitude: 136.0)
    if let preferredCoordinate {
      return Regional3DMapDomain.position(
        latitude: preferredCoordinate.latitude,
        longitude: preferredCoordinate.longitude
      )
    }
    guard showsClouds else { return defaultFocus }
    if let cyclone = preferredCycloneFocus {
      return Regional3DMapDomain.position(
        latitude: cyclone.latitude,
        longitude: cyclone.longitude
      )
    }

    let values: [Float]
    let width: Int
    let height: Int
    let latitudeForRow: (Int) -> Double
    let longitudeForColumn: (Int) -> Double
    if let observation,
       observation.cloudTopSignal.count == observation.width * observation.height {
      values = observation.cloudTopSignal
      width = observation.width
      height = observation.height
      latitudeForRow = { observation.latitude(forRow: $0) }
      longitudeForColumn = { observation.longitude(forColumn: $0) }
    } else {
      guard frame.totalCloud.count == frame.width * frame.height else { return defaultFocus }
      values = frame.totalCloud
      width = frame.width
      height = frame.height
      latitudeForRow = { frame.latitude(forRow: $0) }
      longitudeForColumn = { frame.longitude(forColumn: $0) }
    }

    let rowStep = max(height / 44, 2)
    let columnStep = max(width / 52, 2)
    var bestScore: Float = -1
    var bestRow = height / 2
    var bestColumn = width / 2
    for row in stride(from: 2, to: max(height - 2, 3), by: rowStep) {
      for column in stride(from: 2, to: max(width - 2, 3), by: columnStep) {
        var sum: Float = 0
        var count: Float = 0
        for sampleRow in (row - 2)...(row + 2) {
          for sampleColumn in (column - 2)...(column + 2) {
            sum += values[sampleRow * width + sampleColumn]
            count += 1
          }
        }
        let cloud = sum / max(count, 1)
        let latitude = latitudeForRow(row)
        var rainBias: Float = 0
        if observation == nil,
           frame.precipitationMMH.count == frame.width * frame.height {
          rainBias = smoothstep(0.3, 8.0, frame.precipitationMMH[row * frame.width + column]) * 0.28
        }
        let tropicalBias: Float = (5...32).contains(latitude) ? 0.08 : 0
        let score = cloud + tropicalBias + rainBias
        if score > bestScore {
          bestScore = score
          bestRow = row
          bestColumn = column
        }
      }
    }
    return Regional3DMapDomain.position(
      latitude: latitudeForRow(bestRow),
      longitude: longitudeForColumn(bestColumn)
    )
  }

  private func refinedCycloneFocus(
    observation: RegionalHimawariObservation?
  ) -> RegionalTropicalCycloneCandidate? {
    guard let official = cycloneFocus,
          official.isOfficial,
          let observation,
          observation.cloudTopSignal.count == observation.width * observation.height else {
      return nil
    }
    let rowRadius = max(Int((3 / observation.latitudeIncrement).rounded()), 1)
    let columnRadius = max(Int((3 / observation.longitudeIncrement).rounded()), 1)
    let officialRow = Int(
      ((observation.latitudeFirst - official.latitude) / observation.latitudeIncrement).rounded()
    )
    let officialColumn = Int(
      ((official.longitude - observation.longitudeFirst) / observation.longitudeIncrement).rounded()
    )
    let rowRange = max(2, officialRow - rowRadius)...min(observation.height - 3, officialRow + rowRadius)
    let columnRange = max(2, officialColumn - columnRadius)...min(
      observation.width - 3,
      officialColumn + columnRadius
    )
    guard !rowRange.isEmpty, !columnRange.isEmpty else { return nil }

    func localMean(row: Int, column: Int, radius: Int) -> Float {
      var sum: Float = 0
      var count: Float = 0
      for sampleRow in (row - radius)...(row + radius) {
        for sampleColumn in (column - radius)...(column + radius) {
          sum += observation.cloudTopSignal[sampleRow * observation.width + sampleColumn]
          count += 1
        }
      }
      return sum / max(count, 1)
    }

    var bestScore: Float = 0
    var bestRow = officialRow
    var bestColumn = officialColumn
    for row in rowRange {
      let latitude = observation.latitude(forRow: row)
      let latitudeScale = max(cos(latitude * .pi / 180), 0.35)
      for column in columnRange {
        let center = localMean(row: row, column: column, radius: 1)
        var annulusSum: Float = 0
        var annulusCount: Float = 0
        for rowOffset in -6...6 {
          for columnOffset in -6...6 {
            let latitudeDistance = Double(rowOffset) * observation.latitudeIncrement
            let longitudeDistance = Double(columnOffset) * observation.longitudeIncrement * latitudeScale
            let distance = hypot(latitudeDistance, longitudeDistance)
            guard (0.6...1.5).contains(distance) else { continue }
            let sampleRow = row + rowOffset
            let sampleColumn = column + columnOffset
            guard (0..<observation.height).contains(sampleRow),
                  (0..<observation.width).contains(sampleColumn) else { continue }
            annulusSum += observation.cloudTopSignal[sampleRow * observation.width + sampleColumn]
            annulusCount += 1
          }
        }
        let annulus = annulusSum / max(annulusCount, 1)
        let distanceFromOfficial = hypot(
          latitude - official.latitude,
          (observation.longitude(forColumn: column) - official.longitude) * latitudeScale
        )
        let distancePenalty = Float(max(distanceFromOfficial - 1.5, 0)) * 0.08
        let score = annulus - center - distancePenalty
        if annulus > 0.66, score > bestScore {
          bestScore = score
          bestRow = row
          bestColumn = column
        }
      }
    }
    guard bestScore > 0.12 else { return nil }
    return RegionalTropicalCycloneCandidate(
      latitude: observation.latitude(forRow: bestRow),
      longitude: observation.longitude(forColumn: bestColumn),
      confidence: min(max(bestScore * 2.2, 0.55), 1),
      cyclonicVorticity: official.cyclonicVorticity,
      isOfficial: true
    )
  }

  private func makeCloudDensitySampler(
    observation: RegionalHimawariObservation?
  ) -> (SIMD3<Float>) -> Float {
    guard showsClouds else { return { _ in 0 } }
    let frame = frame
    return { position in
      let coordinate = coordinate(for: position)
      let altitude = position.y
      if let observation,
         observation.cloudTopSignal.count == observation.width * observation.height {
        let signal = sampleGrid(
          observation.cloudTopSignal,
          width: observation.width,
          height: observation.height,
          latitudeFirst: observation.latitudeFirst,
          latitudeLast: observation.latitude(forRow: observation.height - 1),
          longitudeFirst: observation.longitudeFirst,
          longitudeLast: observation.longitude(forColumn: observation.width - 1),
          coordinate: coordinate
        )
        let center = 0.060 + signal * 0.075
        return min(max(signal * verticalCloudDensity(altitude: altitude, center: center, radius: 0.070), 0), 1)
      }

      let totalCloud = sampleGrid(
        frame.totalCloud,
        width: frame.width,
        height: frame.height,
        latitudeFirst: frame.latitudeFirst,
        latitudeLast: frame.latitudeLast,
        longitudeFirst: frame.longitudeFirst,
        longitudeLast: frame.longitudeLast,
        coordinate: coordinate
      )
      let rain = sampleGrid(
        frame.precipitationMMH,
        width: frame.width,
        height: frame.height,
        latitudeFirst: frame.latitudeFirst,
        latitudeLast: frame.latitudeLast,
        longitudeFirst: frame.longitudeFirst,
        longitudeLast: frame.longitudeLast,
        coordinate: coordinate
      )
      let rainSignal = smoothstep(0.25, 8.0, rain)
      if frame.cloudLayerMode == .totalOnly {
        let center = 0.075 + rainSignal * 0.055
        let radius = 0.060 + rainSignal * 0.040
        let cloudDensity = totalCloud * verticalCloudDensity(
          altitude: altitude,
          center: center,
          radius: radius
        )
        let convectiveDensity = rainSignal * verticalCloudDensity(
          altitude: altitude,
          center: center + 0.065,
          radius: 0.095
        )
        return min(max(max(cloudDensity, convectiveDensity), 0), 1)
      }

      let low = sampleGrid(
        frame.lowCloud,
        width: frame.width,
        height: frame.height,
        latitudeFirst: frame.latitudeFirst,
        latitudeLast: frame.latitudeLast,
        longitudeFirst: frame.longitudeFirst,
        longitudeLast: frame.longitudeLast,
        coordinate: coordinate
      ) * verticalCloudDensity(altitude: altitude, center: 0.055, radius: 0.050)
      let middle = sampleGrid(
        frame.middleCloud,
        width: frame.width,
        height: frame.height,
        latitudeFirst: frame.latitudeFirst,
        latitudeLast: frame.latitudeLast,
        longitudeFirst: frame.longitudeFirst,
        longitudeLast: frame.longitudeLast,
        coordinate: coordinate
      ) * verticalCloudDensity(altitude: altitude, center: 0.130, radius: 0.052)
      let high = sampleGrid(
        frame.highCloud,
        width: frame.width,
        height: frame.height,
        latitudeFirst: frame.latitudeFirst,
        latitudeLast: frame.latitudeLast,
        longitudeFirst: frame.longitudeFirst,
        longitudeLast: frame.longitudeLast,
        coordinate: coordinate
      ) * verticalCloudDensity(altitude: altitude, center: 0.205, radius: 0.058)
      let convective = rainSignal * verticalCloudDensity(altitude: altitude, center: 0.155, radius: 0.105)
      return min(max(max(max(low, middle), max(high, convective)), 0), 1)
    }
  }

  private func coordinate(for position: SIMD3<Float>) -> CLLocationCoordinate2D {
    let u = Double(min(max(position.x / Regional3DMapDomain.planeWidth + 0.5, 0), 1))
    let v = Double(min(max(position.z / Regional3DMapDomain.planeDepth + 0.5, 0), 1))
    return MKMapPoint(
      x: Regional3DMapDomain.mapRect.minX + Regional3DMapDomain.mapRect.width * u,
      y: Regional3DMapDomain.mapRect.minY + Regional3DMapDomain.mapRect.height * v
    ).coordinate
  }

  private func sampleGrid(
    _ values: [Float],
    width: Int,
    height: Int,
    latitudeFirst: Double,
    latitudeLast: Double,
    longitudeFirst: Double,
    longitudeLast: Double,
    coordinate: CLLocationCoordinate2D
  ) -> Float {
    guard values.count == width * height, width > 1, height > 1 else { return 0 }
    let rowFraction = (coordinate.latitude - latitudeFirst)
      / max(abs(latitudeLast - latitudeFirst), 0.0001)
      * (latitudeLast >= latitudeFirst ? 1 : -1)
    let columnFraction = (coordinate.longitude - longitudeFirst)
      / max(abs(longitudeLast - longitudeFirst), 0.0001)
      * (longitudeLast >= longitudeFirst ? 1 : -1)
    let rowPosition = min(max(rowFraction, 0), 1) * Double(height - 1)
    let columnPosition = min(max(columnFraction, 0), 1) * Double(width - 1)
    let row0 = Int(rowPosition.rounded(.down))
    let column0 = Int(columnPosition.rounded(.down))
    let row1 = min(row0 + 1, height - 1)
    let column1 = min(column0 + 1, width - 1)
    let rowAmount = Float(rowPosition - Double(row0))
    let columnAmount = Float(columnPosition - Double(column0))
    let top = values[row0 * width + column0]
      + (values[row0 * width + column1] - values[row0 * width + column0]) * columnAmount
    let bottom = values[row1 * width + column0]
      + (values[row1 * width + column1] - values[row1 * width + column0]) * columnAmount
    return min(max(top + (bottom - top) * rowAmount, 0), 1)
  }

  private func nowcastAnchoredCanopy(_ modelValues: [Float]) -> [Float] {
    guard showsObservation,
          nowcastObservationWeight > 0,
          modelValues.count == frame.width * frame.height,
          let observation,
          observation.cloudTopSignal.count == observation.width * observation.height else {
      return modelValues
    }
    // Convert observation and model to the same visible-canopy domain before
    // blending. Blending raw values and then thresholding made large areas pop
    // into existence when the fading observation crossed the nonlinear mask.
    let observationLatitudeLast = observation.latitude(forRow: observation.height - 1)
    let observationLongitudeLast = observation.longitude(forColumn: observation.width - 1)
    var result = modelValues
    for row in 0..<frame.height {
      for column in 0..<frame.width {
        let index = row * frame.width + column
        let observed = sampleGrid(
          observation.cloudTopSignal,
          width: observation.width,
          height: observation.height,
          latitudeFirst: observation.latitudeFirst,
          latitudeLast: observationLatitudeLast,
          longitudeFirst: observation.longitudeFirst,
          longitudeLast: observationLongitudeLast,
          coordinate: CLLocationCoordinate2D(
            latitude: frame.latitude(forRow: row),
            longitude: frame.longitude(forColumn: column)
          )
        )
        let model = min(max(modelValues[index], 0), 1)
        let observedCanopy = forecastCanopyValue(observed)
        result[index] = model + (observedCanopy - model) * nowcastObservationWeight
      }
    }
    return result
  }

  private var forecastCanopyOpacity: Float {
    // Do not dim the whole canopy as the IR nowcast weight fades. Source
    // blending already transitions observation to model values per pixel.
    0.82
  }

  private func verticalCloudDensity(altitude: Float, center: Float, radius: Float) -> Float {
    let normalized = (altitude - center) / max(radius, 0.001)
    return Float(exp(Double(-normalized * normalized * 1.45)))
  }

  private func makeInfraredGeometrySignal(
    values: [Float],
    observation: RegionalHimawariObservation
  ) -> [Float] {
    let width = observation.width
    let height = observation.height
    guard values.count == width * height else { return values }

    var broad = [Float](repeating: 0, count: values.count)
    for row in 0..<height {
      for column in 0..<width {
        var weighted: Float = 0
        var weightTotal: Float = 0
        for rowOffset in -2...2 {
          for columnOffset in -2...2 {
            let sampleRow = min(max(row + rowOffset, 0), height - 1)
            let sampleColumn = min(max(column + columnOffset, 0), width - 1)
            let distanceSquared = Float(rowOffset * rowOffset + columnOffset * columnOffset)
            let weight: Float = 1 / (1 + distanceSquared * 0.72)
            weighted += values[sampleRow * width + sampleColumn] * weight
            weightTotal += weight
          }
        }
        broad[row * width + column] = weighted / max(weightTotal, 0.001)
      }
    }

    var geometry = broad
    for index in values.indices {
      let detail = min(max(values[index] - broad[index], -0.18), 0.12)
      geometry[index] = min(max(broad[index] + detail * 0.22, 0), 1)
    }

    return geometry
  }

  private func makeInfraredCloudSurfaceMesh(
    observation: RegionalHimawariObservation,
    values: [Float]
  ) -> MeshResource? {
    guard values.count == observation.width * observation.height else { return nil }
    let step = quality == .light ? 3 : 1
    let rows = sampledIndices(count: observation.height, step: step)
    let columns = sampledIndices(count: observation.width, step: step)
    guard rows.count >= 2, columns.count >= 2 else { return nil }

    let baseHeight: Float = 0.014
    let heightScale: Float = 0.014
    let normalRadius = max(step * 2, 2)
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var textureCoordinates: [SIMD2<Float>] = []
    positions.reserveCapacity(rows.count * columns.count)
    normals.reserveCapacity(rows.count * columns.count)
    textureCoordinates.reserveCapacity(rows.count * columns.count)

    for row in rows {
      for column in columns {
        let signal = infraredSurfaceSignal(values[row * observation.width + column])
        let point = Regional3DMapDomain.position(
          latitude: observation.latitude(forRow: row),
          longitude: observation.longitude(forColumn: column)
        )
        positions.append(SIMD3<Float>(point.x, baseHeight + signal * heightScale, point.y))

        let leftColumn = max(column - normalRadius, 0)
        let rightColumn = min(column + normalRadius, observation.width - 1)
        let upRow = max(row - normalRadius, 0)
        let downRow = min(row + normalRadius, observation.height - 1)
        let left = infraredSurfaceSignal(values[row * observation.width + leftColumn])
        let right = infraredSurfaceSignal(values[row * observation.width + rightColumn])
        let up = infraredSurfaceSignal(values[upRow * observation.width + column])
        let down = infraredSurfaceSignal(values[downRow * observation.width + column])
        let sampleWidth = Regional3DMapDomain.planeWidth
          * Float(max(rightColumn - leftColumn, 1)) / Float(max(observation.width - 1, 1))
        let sampleDepth = Regional3DMapDomain.planeDepth
          * Float(max(downRow - upRow, 1)) / Float(max(observation.height - 1, 1))
        let slopeX = (right - left) * heightScale / max(sampleWidth, 0.0001) * 0.58
        let slopeZ = (down - up) * heightScale / max(sampleDepth, 0.0001) * 0.58
        normals.append(simd_normalize(SIMD3<Float>(-slopeX, 1, -slopeZ)))
        textureCoordinates.append(SIMD2<Float>(
          Float(column) / Float(max(observation.width - 1, 1)),
          1 - Float(row) / Float(max(observation.height - 1, 1))
        ))
      }
    }

    var indices: [UInt32] = []
    indices.reserveCapacity((rows.count - 1) * (columns.count - 1) * 12)
    let firstTopLeft = positions[0]
    let firstTopRight = positions[1]
    let firstBottomLeft = positions[columns.count]
    let facesUp = simd_cross(
      firstBottomLeft - firstTopLeft,
      firstTopRight - firstTopLeft
    ).y >= 0
    for rowIndex in 0..<(rows.count - 1) {
      for columnIndex in 0..<(columns.count - 1) {
        let sourceRow0 = rows[rowIndex]
        let sourceRow1 = rows[rowIndex + 1]
        let sourceColumn0 = columns[columnIndex]
        let sourceColumn1 = columns[columnIndex + 1]
        let signals = [
          values[sourceRow0 * observation.width + sourceColumn0],
          values[sourceRow0 * observation.width + sourceColumn1],
          values[sourceRow1 * observation.width + sourceColumn0],
          values[sourceRow1 * observation.width + sourceColumn1]
        ]
        guard signals.max() ?? 0 > 0.10,
              signals.reduce(0, +) / 4 > 0.035 else {
          continue
        }
        let topLeft = UInt32(rowIndex * columns.count + columnIndex)
        let topRight = topLeft + 1
        let bottomLeft = UInt32((rowIndex + 1) * columns.count + columnIndex)
        let bottomRight = bottomLeft + 1
        if facesUp {
          indices.append(contentsOf: [
            topLeft, bottomLeft, topRight,
            topRight, bottomLeft, bottomRight
          ])
        } else {
          indices.append(contentsOf: [
            topLeft, topRight, bottomLeft,
            topRight, bottomRight, bottomLeft
          ])
        }
      }
    }
    // RealityKit exposes material face-culling control only from iOS 18.
    // Duplicate each triangle with reversed winding so iOS 17 flight cameras
    // can pass below the canopy without making the cloud disappear.
    let canopyFrontFaces = indices
    for triangleStart in stride(from: 0, to: canopyFrontFaces.count, by: 3) {
      indices.append(contentsOf: [
        canopyFrontFaces[triangleStart],
        canopyFrontFaces[triangleStart + 2],
        canopyFrontFaces[triangleStart + 1]
      ])
    }
    guard !indices.isEmpty else { return nil }

    var descriptor = MeshDescriptor(name: "HimawariInfraredCloudSurface")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(textureCoordinates)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makeInfraredCloudMaterial(
    values: [Float],
    observation: RegionalHimawariObservation
  ) -> PhysicallyBasedMaterial {
    var material = PhysicallyBasedMaterial()
    if let image = infraredToneImage(
      values: values,
      width: observation.width,
      height: observation.height
    ), let texture = try? TextureResource.generate(
      from: image,
      withName: "HimawariIRCloudTone-\(Int(observation.validTime.timeIntervalSince1970))",
      options: TextureResource.CreateOptions(semantic: .color)
    ) {
      material.baseColor = .init(tint: .white, texture: MaterialParameters.Texture(texture))
    } else {
      material.baseColor = .init(tint: UIColor(white: 0.94, alpha: 1))
    }
    material.emissiveColor = .init(color: UIColor(white: 0.035, alpha: 1))
    material.roughness = 0.94
    material.metallic = 0.0
    material.blending = .transparent(opacity: 0.98)
    return material
  }

  private func infraredToneImage(values: [Float], width: Int, height: Int) -> CGImage? {
    guard values.count == width * height else { return nil }
    var pixels = [UInt8](repeating: 255, count: width * height * 4)
    let light = simd_normalize(SIMD3<Float>(-0.52, 0.78, -0.34))
    for row in 0..<height {
      for column in 0..<width {
        let index = row * width + column
        let signal = min(max(values[index], 0), 1)
        let left = values[row * width + max(column - 2, 0)]
        let right = values[row * width + min(column + 2, width - 1)]
        let up = values[max(row - 2, 0) * width + column]
        let down = values[min(row + 2, height - 1) * width + column]
        let normal = simd_normalize(SIMD3<Float>(
          (left - right) * 0.82,
          1.0,
          (up - down) * 0.82
        ))
        let diffuse = max(simd_dot(normal, light), 0)
        let neighborhood = (left + right + up + down) * 0.25
        let localDetail = signal - neighborhood
        let softShade = 0.82 + diffuse * 0.18
        let baseTone = 0.72 + pow(signal, 0.70) * 0.25
        let tone = min(max(baseTone * softShade + localDetail * 0.15, 0.46), 0.985)
        let red = UInt8(tone * 255)
        let offset = index * 4
        let opacitySignal = pow(smoothstep(0.10, 0.78, signal), 1.10)
        let alpha = opacitySignal * (0.08 + signal * 0.72)
        pixels[offset] = red
        pixels[offset + 1] = UInt8(min(255, Int(red) + 2))
        pixels[offset + 2] = UInt8(min(255, Int(red) + 4))
        pixels[offset + 3] = UInt8(alpha * 255)
      }
    }
    return makeImage(pixels: pixels, width: width, height: height)
  }

  private func infraredSurfaceSignal(_ value: Float) -> Float {
    let feathered = smoothstep(0.025, 0.42, value)
    return pow(min(max(value, 0), 1), 0.84) * feathered
  }

  private func sampledIndices(count: Int, step: Int) -> [Int] {
    guard count > 0 else { return [] }
    var result = Array(stride(from: 0, to: count, by: max(step, 1)))
    if result.last != count - 1 {
      result.append(count - 1)
    }
    return result
  }

  private func refinedSampledIndices(
    _ base: [Int],
    count: Int,
    center: Int,
    radius: Int
  ) -> [Int] {
    var indices = Set(base)
    for index in max(center - radius, 0)...min(center + radius, count - 1) {
      indices.insert(index)
    }
    return indices.sorted()
  }

  private func makeCloudCanopyMesh(
    values: [Float],
    gridWidth: Int,
    gridHeight: Int,
    latitudeForRow: (Int) -> Double,
    longitudeForColumn: (Int) -> Double,
    baseHeight: Float,
    lift: Float,
    seed: UInt32,
    threshold: Float,
    windU: [Float]? = nil,
    windV: [Float]? = nil,
    textureName: String
  ) -> MeshResource? {
    guard gridWidth >= 2,
          gridHeight >= 2,
          values.count == gridWidth * gridHeight else { return nil }
    // Forecast canopies are close enough to the camera that a two-cell stride
    // still exposes triangular peaks. Full source-grid tessellation is only
    // about 15k vertices for the regional frame; reserve two-cell sampling for
    // the explicit light profile.
    let step = quality == .light ? 2 : 1
    var rows = sampledIndices(count: gridHeight, step: step)
    var columns = sampledIndices(count: gridWidth, step: step)
    if step > 1, let cycloneFocus, cycloneFocus.isOfficial {
      let centerRow = (0..<gridHeight).min { first, second in
        abs(latitudeForRow(first) - cycloneFocus.latitude)
          < abs(latitudeForRow(second) - cycloneFocus.latitude)
      } ?? gridHeight / 2
      let centerColumn = (0..<gridWidth).min { first, second in
        abs(longitudeForColumn(first) - cycloneFocus.longitude)
          < abs(longitudeForColumn(second) - cycloneFocus.longitude)
      } ?? gridWidth / 2
      let latitudeSpacing = gridHeight > 1
        ? max(abs(latitudeForRow(1) - latitudeForRow(0)), 0.01)
        : 0.25
      let longitudeSpacing = gridWidth > 1
        ? max(abs(longitudeForColumn(1) - longitudeForColumn(0)), 0.01)
        : 0.25
      let latitudeScale = max(cos(cycloneFocus.latitude * .pi / 180), 0.35)
      let refinementRadiusDegrees = 3.2
      let rowRadius = max(Int((refinementRadiusDegrees / latitudeSpacing).rounded(.up)), step)
      let columnRadius = max(
        Int((refinementRadiusDegrees / (longitudeSpacing * latitudeScale)).rounded(.up)),
        step
      )
      rows = refinedSampledIndices(
        rows,
        count: gridHeight,
        center: centerRow,
        radius: rowRadius
      )
      columns = refinedSampledIndices(
        columns,
        count: gridWidth,
        center: centerColumn,
        radius: columnRadius
      )
    }
    guard rows.count >= 2, columns.count >= 2 else { return nil }
    let phase = Float(seed % 997) * 0.013
    let hasWind = windU?.count == values.count && windV?.count == values.count

    func flowCoordinates(row: Int, column: Int) -> (along: Float, across: Float, amount: Float) {
      guard hasWind, let windU, let windV else {
        return (Float(column), Float(row), 0)
      }
      let index = row * gridWidth + column
      let u = windU[index]
      let rowwardV = -windV[index]
      let speed = hypot(u, rowwardV)
      guard speed > 0.5 else { return (Float(column), Float(row), 0) }
      let directionX = u / speed
      let directionY = rowwardV / speed
      let x = Float(column)
      let y = Float(row)
      return (
        x * directionX + y * directionY,
        -x * directionY + y * directionX,
        smoothstep(2.0, 24.0, speed)
      )
    }

    func height(row: Int, column: Int) -> Float {
      let value = min(max(values[row * gridWidth + column], 0), 1)
      let signal = smoothstep(threshold * 0.24, 0.86, value)
      let x = Float(column)
      let y = Float(row)
      let broad = sin(x * 0.17 + y * 0.11 + phase) * 0.52
      let middle = sin(x * 0.43 - y * 0.29 + phase * 1.7) * 0.28
      let fine = sin(x * 0.91 + y * 0.67 - phase * 0.8) * 0.055
      let flow = flowCoordinates(row: row, column: column)
      let flowBroad = sin(flow.across * 0.24 + flow.along * 0.030 + phase) * 0.48
      let flowMiddle = sin(flow.across * 0.51 - flow.along * 0.075 + phase * 1.7) * 0.24
      let unaligned = broad + middle
      let aligned = flowBroad + flowMiddle
      let billow = unaligned + (aligned - unaligned) * flow.amount * 0.62 + fine
      let reliefScale: Float
      if isDemoWeather {
        reliefScale = textureName.contains("Convective") ? 0.62 : 0.40
      } else {
        reliefScale = textureName.contains("Convective") ? 0.48 : 0.22
      }
      return baseHeight
        + signal * lift * max(
          0.16,
          0.24 + signal * 0.64 + billow * (isDemoWeather ? 0.14 : 0.075)
        ) * reliefScale
    }

    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var textureCoordinates: [SIMD2<Float>] = []
    positions.reserveCapacity(rows.count * columns.count)
    normals.reserveCapacity(rows.count * columns.count)
    textureCoordinates.reserveCapacity(rows.count * columns.count)
    for row in rows {
      for column in columns {
        let point = Regional3DMapDomain.position(
          latitude: latitudeForRow(row),
          longitude: longitudeForColumn(column)
        )
        positions.append(SIMD3<Float>(point.x, height(row: row, column: column), point.y))

        let normalRadius = max(step * 2, 2)
        let leftColumn = max(column - normalRadius, 0)
        let rightColumn = min(column + normalRadius, gridWidth - 1)
        let upRow = max(row - normalRadius, 0)
        let downRow = min(row + normalRadius, gridHeight - 1)
        let sampleWidth = Regional3DMapDomain.planeWidth
          * Float(max(rightColumn - leftColumn, 1)) / Float(max(gridWidth - 1, 1))
        let sampleDepth = Regional3DMapDomain.planeDepth
          * Float(max(downRow - upRow, 1)) / Float(max(gridHeight - 1, 1))
        let slopeX = (height(row: row, column: rightColumn) - height(row: row, column: leftColumn))
          / max(sampleWidth, 0.0001) * 0.42
        let slopeZ = (height(row: downRow, column: column) - height(row: upRow, column: column))
          / max(sampleDepth, 0.0001) * 0.42
        normals.append(simd_normalize(SIMD3<Float>(-slopeX, 1, -slopeZ)))
        textureCoordinates.append(SIMD2<Float>(
          Float(column) / Float(max(gridWidth - 1, 1)),
          1 - Float(row) / Float(max(gridHeight - 1, 1))
        ))
      }
    }

    var indices: [UInt32] = []
    indices.reserveCapacity((rows.count - 1) * (columns.count - 1) * 6)
    let firstTopLeft = positions[0]
    let firstTopRight = positions[1]
    let firstBottomLeft = positions[columns.count]
    let facesUp = simd_cross(
      firstBottomLeft - firstTopLeft,
      firstTopRight - firstTopLeft
    ).y >= 0
    for rowIndex in 0..<(rows.count - 1) {
      for columnIndex in 0..<(columns.count - 1) {
        // Live forecasts keep stable topology across frames. The static demo
        // can instead omit genuinely clear cells: RealityKit may still write
        // depth for a fully transparent textured triangle, which exposed the
        // blue rectangular artifacts around the showcase cloud field.
        if isDemoWeather {
          let sourceTop = rows[rowIndex]
          let sourceBottom = rows[rowIndex + 1]
          let sourceLeft = columns[columnIndex]
          let sourceRight = columns[columnIndex + 1]
          let topLeftValue = values[sourceTop * gridWidth + sourceLeft]
          let topRightValue = values[sourceTop * gridWidth + sourceRight]
          let bottomLeftValue = values[sourceBottom * gridWidth + sourceLeft]
          let bottomRightValue = values[sourceBottom * gridWidth + sourceRight]
          let cellMaximum = max(
            topLeftValue,
            topRightValue,
            bottomLeftValue,
            bottomRightValue
          )
          let cellMean = (
            topLeftValue + topRightValue + bottomLeftValue + bottomRightValue
          ) * 0.25
          let isShowcaseHeightmap = textureName.contains("ShowcaseHeightmap")
          let maximumCutoff = isShowcaseHeightmap ? 0.075 : max(threshold, 0.14)
          let meanCutoff = isShowcaseHeightmap ? 0.040 : max(threshold * 0.72, 0.09)
          guard cellMaximum >= maximumCutoff,
                cellMean >= meanCutoff else { continue }
        }
        let topLeft = UInt32(rowIndex * columns.count + columnIndex)
        let topRight = topLeft + 1
        let bottomLeft = UInt32((rowIndex + 1) * columns.count + columnIndex)
        let bottomRight = bottomLeft + 1
        if facesUp {
          indices.append(contentsOf: [
            topLeft, bottomLeft, topRight,
            topRight, bottomLeft, bottomRight
          ])
        } else {
          indices.append(contentsOf: [
            topLeft, topRight, bottomLeft,
            topRight, bottomRight, bottomLeft
          ])
        }
      }
    }
    // RealityKit on iOS 17 does not expose material face culling controls.
    // Add the reversed winding explicitly so the same continuous cloud field
    // remains visible from overview (above) and flight/cloud approaches
    // (below). Without this, changing the camera angle made whole demo cloud
    // areas disappear even though the source weather field was unchanged.
    if !isDemoWeather {
      let frontFaceIndices = indices
      for index in stride(from: 0, to: frontFaceIndices.count, by: 3) {
        indices.append(contentsOf: [
          frontFaceIndices[index],
          frontFaceIndices[index + 2],
          frontFaceIndices[index + 1]
        ])
      }
    }
    guard !indices.isEmpty else { return nil }

    var descriptor = MeshDescriptor(name: textureName)
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(textureCoordinates)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    do {
      let mesh = try MeshResource.generate(from: [descriptor])
      #if DEBUG
      let mean = values.reduce(Float(0), +) / Float(max(values.count, 1))
      let meanText = String(format: "%.3f", mean)
      let windingText = facesUp ? "forward" : "reversed"
      print(
        "[ExtremeWeather][Regional3D] canopy=\(textureName) values=\(values.count) "
          + "mean=\(meanText) vertices=\(positions.count) triangles=\(indices.count / 3) "
          + "winding=\(windingText)"
      )
      #endif
      return mesh
    } catch {
      #if DEBUG
      print("[ExtremeWeather][Regional3D] canopy=\(textureName) failed: \(error)")
      #endif
      return nil
    }
  }

  private func makeCloudCanopyMaterial(
    values: [Float],
    coverageValues: [Float]? = nil,
    opticalProminenceValues: [Float]? = nil,
    width: Int,
    height: Int,
    color: SIMD3<Float>,
    threshold: Float,
    opacity: Float,
    windU: [Float]? = nil,
    windV: [Float]? = nil,
    textureName: String
  ) -> UnlitMaterial {
    // The texture already contains cloud-top lighting. A second PBR lighting
    // pass exposed the height-field triangles as polygon facets, especially
    // while the camera was close to a forecast canopy.
    var material = UnlitMaterial()
    let tint = UIColor(
      red: CGFloat(color.x),
      green: CGFloat(color.y),
      blue: CGFloat(color.z),
      alpha: 1
    )
    if let image = cloudCanopyToneImage(
      values: values,
      coverageValues: coverageValues,
      opticalProminenceValues: opticalProminenceValues,
      width: width,
      height: height,
      threshold: threshold,
      windU: windU,
      windV: windV
    ),
       let texture = try? TextureResource.generate(
         from: image,
         withName: "\(textureName)-\(frame.forecastHour)",
         options: TextureResource.CreateOptions(semantic: .color)
       ) {
      material.color = .init(tint: tint, texture: MaterialParameters.Texture(texture))
    } else {
      material.color = .init(tint: tint)
    }
    material.blending = .transparent(opacity: .init(scale: opacity))
    return material
  }

  private func cloudCanopyToneImage(
    values: [Float],
    coverageValues: [Float]?,
    opticalProminenceValues: [Float]?,
    width: Int,
    height: Int,
    threshold: Float,
    windU: [Float]?,
    windV: [Float]?
  ) -> CGImage? {
    guard values.count == width * height else { return nil }
    func sample(_ field: [Float], x: Float, y: Float) -> Float {
      let clampedX = min(max(x, 0), Float(width - 1))
      let clampedY = min(max(y, 0), Float(height - 1))
      let x0 = Int(clampedX.rounded(.down))
      let y0 = Int(clampedY.rounded(.down))
      let x1 = min(x0 + 1, width - 1)
      let y1 = min(y0 + 1, height - 1)
      let amountX = clampedX - Float(x0)
      let amountY = clampedY - Float(y0)
      let top = field[y0 * width + x0]
        + (field[y0 * width + x1] - field[y0 * width + x0]) * amountX
      let bottom = field[y1 * width + x0]
        + (field[y1 * width + x1] - field[y1 * width + x0]) * amountX
      return top + (bottom - top) * amountY
    }
    func unitNoise(_ gridX: Int, _ gridY: Int, salt: UInt32) -> Float {
      var hash = UInt32(truncatingIfNeeded: gridX) &* 0x9E37_79B1
      hash ^= UInt32(truncatingIfNeeded: gridY) &* 0x85EB_CA77
      hash ^= salt
      hash ^= hash >> 16
      hash &*= 0x7FEB_352D
      hash ^= hash >> 15
      hash &*= 0x846C_A68B
      hash ^= hash >> 16
      return Float(hash & 0x00FF_FFFF) / Float(0x00FF_FFFF)
    }
    func coherentNoise(_ x: Float, _ y: Float, scale: Float, salt: UInt32) -> Float {
      let scaledX = x / scale
      let scaledY = y / scale
      let x0 = Int(scaledX.rounded(.down))
      let y0 = Int(scaledY.rounded(.down))
      let amountX = scaledX - Float(x0)
      let amountY = scaledY - Float(y0)
      let smoothX = amountX * amountX * (3 - 2 * amountX)
      let smoothY = amountY * amountY * (3 - 2 * amountY)
      let topLeft = unitNoise(x0, y0, salt: salt)
      let topRight = unitNoise(x0 + 1, y0, salt: salt)
      let bottomLeft = unitNoise(x0, y0 + 1, salt: salt)
      let bottomRight = unitNoise(x0 + 1, y0 + 1, salt: salt)
      let top = topLeft + (topRight - topLeft) * smoothX
      let bottom = bottomLeft + (bottomRight - bottomLeft) * smoothX
      return top + (bottom - top) * smoothY
    }
    // Keep the weather grid as the source of truth, but rasterize the canopy
    // more finely. This removes visible model-cell/polygon edges without
    // increasing the RealityKit mesh or forecast-download cost.
    let textureScale: Int = switch quality {
    case .light: 1
    case .automatic: 2
    case .detailed: 2
    }
    let outputWidth = max(width * textureScale, 2)
    let outputHeight = max(height * textureScale, 2)
    var pixels = [UInt8](repeating: 255, count: outputWidth * outputHeight * 4)
    let hasWind = windU?.count == values.count && windV?.count == values.count
    let hasFractionalCoverage = coverageValues?.count == values.count
    let hasOpticalProminence = opticalProminenceValues?.count == values.count
    for outputRow in 0..<outputHeight {
      for outputColumn in 0..<outputWidth {
        let x = Float(outputColumn) / Float(outputWidth - 1) * Float(width - 1)
        let y = Float(outputRow) / Float(outputHeight - 1) * Float(height - 1)
        let signal = min(max(sample(values, x: x, y: y), 0), 1)
        let coverageSignal = hasFractionalCoverage
          ? min(max(sample(coverageValues ?? values, x: x, y: y), 0), 1)
          : signal
        let opticalSignal = hasOpticalProminence
          ? min(max(sample(opticalProminenceValues ?? values, x: x, y: y), 0), 1)
          : coverageSignal
        let left = sample(values, x: x - 0.85, y: y)
        let right = sample(values, x: x + 0.85, y: y)
        let up = sample(values, x: x, y: y - 0.85)
        let down = sample(values, x: x, y: y + 0.85)
        let localDetail = signal - (left + right + up + down) * 0.25
        let broadNoise = coherentNoise(x, y, scale: 8.5, salt: 0xA341_316C)
        let mediumNoise = coherentNoise(x, y, scale: 3.7, salt: 0xC801_3EA4)
        let fineNoise = coherentNoise(x, y, scale: 1.65, salt: 0xAD90_7A31)
        let defaultFiber = (broadNoise - 0.5) * 0.034
          + (mediumNoise - 0.5) * 0.042
          + (fineNoise - 0.5) * 0.020
        let demoOrganicFiber = (broadNoise - 0.5) * 0.16
          + (mediumNoise - 0.5) * 0.22
          + (fineNoise - 0.5) * 0.12
        var forecastFiber = isDemoWeather ? demoOrganicFiber : defaultFiber
        if !isDemoWeather, hasWind, let windU, let windV {
          let u = sample(windU, x: x, y: y)
          let rowwardV = -sample(windV, x: x, y: y)
          let speed = hypot(u, rowwardV)
          if speed > 0.5 {
            let directionX = u / speed
            let directionY = rowwardV / speed
            let along = x * directionX + y * directionY
            let across = -x * directionY + y * directionX
            let flowFiber = sin(across * 0.43 + along * 0.040) * 0.052
              + sin(across * 0.92 - along * 0.11) * 0.022
              + sin(across * 1.46 + along * 0.17) * 0.010
            let amount = smoothstep(2.0, 24.0, speed) * 0.72
            forecastFiber += (flowFiber - defaultFiber) * amount
          }
        }
        let normal = simd_normalize(SIMD3<Float>(
          (left - right) * 0.92,
          1.0,
          (up - down) * 0.92
        ))
        let light = simd_normalize(SIMD3<Float>(-0.48, 0.82, -0.32))
        let diffuse = max(simd_dot(normal, light), 0)
        let observedTone = min(max(
          0.68 + pow(signal, 0.82) * 0.23 + diffuse * 0.07 + localDetail * 0.20 + defaultFiber,
          0.58
        ), 0.99)
        let forecastWeight = min(max(1 - nowcastObservationWeight, 0), 1)
        let forecastTone = min(max(
          0.72
            + pow(signal, 0.72) * (isDemoWeather ? 0.23 : 0.20)
            + diffuse * 0.07
            + localDetail * (isDemoWeather ? 0.31 : 0.23)
            + forecastFiber,
          isDemoWeather ? 0.48 : 0.62
        ), 0.995)
        let tone = observedTone + (forecastTone - observedTone) * forecastWeight

        // TCDC is the fraction of a model grid cell covered by cloud, not the
        // optical opacity of a sheet spanning the whole cell. The unmasked
        // model coverage is supplied separately from the canopy-strength
        // signal so that it is converted to coherent occupied/clear sub-grid
        // areas exactly once. Himawari keeps its observed alpha at analysis
        // time, while forecast opacity follows layer-aware optical prominence.
        let coherentCoverageNoise = broadNoise * 0.64 + mediumNoise * 0.36
        let coverageThreshold = min(max(
          0.50 + (coherentCoverageNoise - 0.50) * 2.15,
          0.04
        ), 0.96)
        let occupancyFeather = max(0.075, threshold * 0.44)
        let occupied = coverageSignal <= 0.001
          ? 0
          : smoothstep(
            coverageThreshold - occupancyFeather,
            coverageThreshold + occupancyFeather,
            coverageSignal
          )
        let denseForecastAlpha = 0.62 + smoothstep(0.28, 0.94, coverageSignal) * 0.36
        // Horizontal cloud fraction and optical prominence are different
        // quantities. Keep broad high-only cloud as a translucent veil while
        // low/middle cloud and deep overlap remain optically dense.
        // RealityKit's former stochastic occupancy mask converted the broad
        // model canopy into many isolated white islands (a snow-crystal look).
        // Match Metal's continuous TCDC column mask here, and use optical
        // prominence only to separate a faint high-cloud veil from dense
        // low/middle/deep cloud. Texture belongs in tone, not transparency.
        let continuousColumnMask = isDemoWeather
          ? pow(smoothstep(0.045, 0.62, coverageSignal), 0.72)
          : pow(smoothstep(0.12, 0.82, coverageSignal), 0.88)
        // Disturb only the translucent perimeter. Dense cores remain
        // continuous, while the edge receives small coherent billows instead
        // of following rectangular model-grid contours.
        let edgeBand = 1 - smoothstep(0.48, 0.92, continuousColumnMask)
        let organicColumnMask = min(max(
          continuousColumnMask
            + (fineNoise - 0.5) * (isDemoWeather ? 0.30 : 0.18) * edgeBand,
          0
        ), 1)
        let opticalVeil = smoothstep(0.05, 0.34, opticalSignal)
          * (isDemoWeather ? 0.24 : 0.12)
        let opticalCore = smoothstep(0.24, 0.82, opticalSignal)
          * (isDemoWeather ? 0.74 : 0.76)
        let demoSubstructure = isDemoWeather
          ? min(max(
            0.88 + (broadNoise - 0.5) * 0.14
              + (mediumNoise - 0.5) * 0.26
              + (fineNoise - 0.5) * 0.16,
            0.74
          ), 1.0)
          : 1.0
        let opticalForecastAlpha = organicColumnMask
          * (opticalVeil + opticalCore)
          * demoSubstructure
        let referenceCoverageAlpha = isDemoWeather
          ? organicColumnMask
            * (0.55 + smoothstep(0.18, 0.82, coverageSignal) * 0.42)
            * demoSubstructure
          : 0
        let prominenceForecastAlpha = min(
          max(opticalForecastAlpha, referenceCoverageAlpha),
          isDemoWeather ? 0.97 : 0.90
        )
        let observedAlpha = pow(signal, 1.12)
        let forecastAlpha = hasFractionalCoverage
          ? (hasOpticalProminence ? prominenceForecastAlpha : occupied * denseForecastAlpha)
          : observedAlpha
        let alpha = observedAlpha + (forecastAlpha - observedAlpha) * forecastWeight
        // Clear cells are removed from the static demo mesh above. Within a
        // retained cloud cell, avoid fully transparent texels because
        // RealityKit can still write their depth and reveal blue triangles in
        // place of terrain. A faint white fringe is also closer to a real
        // satellite canopy edge.
        let renderedAlpha = isDemoWeather ? max(alpha, 0.26) : alpha
        // TextureResource uses straight alpha for the base-color texture.
        // Premultiplying RGB here and then applying transparent blending again
        // made forecast clouds inherit the blue map color and nearly vanish.
        let value = UInt8(tone * 255)
        let offset = (outputRow * outputWidth + outputColumn) * 4
        pixels[offset] = value
        pixels[offset + 1] = UInt8(min(Float(value) + renderedAlpha * 2, 255))
        pixels[offset + 2] = UInt8(min(Float(value) + renderedAlpha * 5, 255))
        pixels[offset + 3] = UInt8(renderedAlpha * 255)
      }
    }
    // One inexpensive separable-like 3x3 pass prevents residual alpha
    // contours from reading as model-cell polygons after perspective tilt.
    // Keep RGB untouched so the baked cloud-top shading remains crisp.
    if outputWidth > 2, outputHeight > 2 {
      let source = pixels
      for row in 1..<(outputHeight - 1) {
        for column in 1..<(outputWidth - 1) {
          var weightedAlpha = 0
          var totalWeight = 0
          for offsetY in -1...1 {
            for offsetX in -1...1 {
              let weight = (offsetX == 0 ? 2 : 1) * (offsetY == 0 ? 2 : 1)
              let sourceOffset = ((row + offsetY) * outputWidth + column + offsetX) * 4 + 3
              weightedAlpha += Int(source[sourceOffset]) * weight
              totalWeight += weight
            }
          }
          pixels[(row * outputWidth + column) * 4 + 3] = UInt8(weightedAlpha / max(totalWeight, 1))
        }
      }
    }
    return makeImage(pixels: pixels, width: outputWidth, height: outputHeight)
  }

  private func makeCloudMesh(
    values: [Float],
    gridWidth: Int,
    gridHeight: Int,
    latitudeForRow: (Int) -> Double,
    longitudeForColumn: (Int) -> Double,
    baseHeight: Float,
    lift: Float,
    seed: UInt32,
    densityScale: Float,
    altitudeSignalScale: Float,
    heightAspect: Float,
    horizontalScale: Float = 1
  ) -> MeshResource? {
    guard values.count == gridWidth * gridHeight else { return nil }
    let step = isDemoWeather ? 3 : max(quality.meshStep * 2, 8)
    let spacingX = Regional3DMapDomain.planeWidth * Float(step) / Float(max(gridWidth - 1, 1))
    let spacingZ = Regional3DMapDomain.planeDepth * Float(step) / Float(max(gridHeight - 1, 1))
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var indices: [UInt32] = []
    let segments = isDemoWeather ? 16 : 8
    let ringSpecifications: [(radius: Float, height: Float, normalY: Float)] = [
      (0.84, 0.04, 0.20),
      (1.00, 0.34, 0.46),
      (0.72, 0.73, 0.80)
    ]

    for row in stride(from: 0, to: gridHeight, by: step) {
      for column in stride(from: 0, to: gridWidth, by: step) {
        let value = min(max(values[row * gridWidth + column], 0), 1)
        let density = pow(smoothstep(0.08, 0.96, value), 1.22) * densityScale
        var hash = UInt32(truncatingIfNeeded: row &* 73_856_093)
          ^ UInt32(truncatingIfNeeded: column &* 19_349_663)
          ^ seed &* 83_492_791
        hash ^= hash >> 13
        hash &*= 1_274_126_177
        hash ^= hash >> 16
        let random = Float(hash & 0x00FF_FFFF) / Float(0x00FF_FFFF)
        guard density > 0.025, random <= density else { continue }
        var center = Regional3DMapDomain.position(
          latitude: latitudeForRow(row),
          longitude: longitudeForColumn(column)
        )
        let jitterX = Float((hash >> 8) & 0xFF) / 255 - 0.5
        let jitterZ = Float((hash >> 16) & 0xFF) / 255 - 0.5
        center.x += jitterX * spacingX * 0.46
        center.y += jitterZ * spacingZ * 0.46
        let aspectRandom = Float((hash >> 8) & 0xFF) / 255
        let phaseRandom = Float((hash >> 16) & 0xFF) / 255
        let rotation = phaseRandom * .pi * 2
        let radiusX = spacingX * (0.88 + value * 0.34) * (0.88 + aspectRandom * 0.24) * horizontalScale
        let radiusZ = spacingZ * (0.88 + value * 0.34) * (1.10 - aspectRandom * 0.20) * horizontalScale
        let bottom = baseHeight + value * lift * altitudeSignalScale
        let desiredHeight = lift * (0.34 + value * 0.72) * (0.90 + phaseRandom * 0.18)
        let cloudHeight = max(min(desiredHeight, min(radiusX, radiusZ) * heightAspect), 0.004)
        let lean = SIMD2<Float>(
          (aspectRandom - 0.5) * radiusX * 0.20,
          (phaseRandom - 0.5) * radiusZ * 0.20
        )

        let start = UInt32(positions.count)
        for ring in ringSpecifications {
          for segment in 0..<segments {
            let angle = Float(segment) / Float(segments) * .pi * 2 + rotation
            let direction = SIMD2<Float>(cos(angle), sin(angle))
            let lobe = 0.94
              + sin(angle * 3 + phaseRandom * 5.1) * 0.045
              + sin(angle * 5 - aspectRandom * 3.7) * 0.025
            positions.append(SIMD3<Float>(
              center.x + direction.x * radiusX * ring.radius * lobe + lean.x * ring.height,
              bottom + cloudHeight * ring.height,
              center.y + direction.y * radiusZ * ring.radius * lobe + lean.y * ring.height
            ))
            let horizontalNormal = sqrt(max(1 - ring.normalY * ring.normalY, 0))
            normals.append(simd_normalize(SIMD3<Float>(
              direction.x * horizontalNormal,
              ring.normalY,
              direction.y * horizontalNormal
            )))
          }
        }
        let top = UInt32(positions.count)
        positions.append(SIMD3<Float>(center.x + lean.x, bottom + cloudHeight, center.y + lean.y))
        normals.append(SIMD3<Float>(0, 1, 0))
        let bottomCenter = UInt32(positions.count)
        positions.append(SIMD3<Float>(center.x, bottom, center.y))
        normals.append(SIMD3<Float>(0, -1, 0))

        for ringIndex in 0..<(ringSpecifications.count - 1) {
          let ringStart = start + UInt32(ringIndex * segments)
          let nextRingStart = ringStart + UInt32(segments)
          for segment in 0..<segments {
            let next = (segment + 1) % segments
            indices.append(contentsOf: [
              ringStart + UInt32(segment), nextRingStart + UInt32(segment), ringStart + UInt32(next),
              ringStart + UInt32(next), nextRingStart + UInt32(segment), nextRingStart + UInt32(next)
            ])
          }
        }
        let finalRingStart = start + UInt32((ringSpecifications.count - 1) * segments)
        for segment in 0..<segments {
          let next = (segment + 1) % segments
          indices.append(contentsOf: [
            finalRingStart + UInt32(segment), top, finalRingStart + UInt32(next),
            start + UInt32(next), bottomCenter, start + UInt32(segment)
          ])
        }
      }
    }
    guard !indices.isEmpty else { return nil }

    var descriptor = MeshDescriptor(name: "RegionalCloudLayer")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makeDenseCloudMesh(
    values: [Float],
    gridWidth: Int,
    gridHeight: Int,
    latitudeForRow: (Int) -> Double,
    longitudeForColumn: (Int) -> Double,
    baseHeight: Float,
    lift: Float,
    seed: UInt32,
    densityScale: Float,
    altitudeSignalScale: Float,
    heightAspect: Float,
    horizontalScale: Float = 1
  ) -> MeshResource? {
    guard values.count == gridWidth * gridHeight else { return nil }
    let step: Int = switch quality {
    case .light: 12
    case .automatic: 8
    case .detailed: 6
    }
    let spacingX = Regional3DMapDomain.planeWidth * Float(step) / Float(max(gridWidth - 1, 1))
    let spacingZ = Regional3DMapDomain.planeDepth * Float(step) / Float(max(gridHeight - 1, 1))
    // Sampling may be sparse on constrained devices, but individual cloudlets
    // must not grow to the full sampling stride (the old light profile created
    // several-degree white domes).
    let visualStep = min(step, 4)
    let visualSpacingX = Regional3DMapDomain.planeWidth
      * Float(visualStep) / Float(max(gridWidth - 1, 1))
    let visualSpacingZ = Regional3DMapDomain.planeDepth
      * Float(visualStep) / Float(max(gridHeight - 1, 1))
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var textureCoordinates: [SIMD2<Float>] = []
    var indices: [UInt32] = []

    func appendSoftQuad(
      _ corner0: SIMD3<Float>,
      _ corner1: SIMD3<Float>,
      _ corner2: SIMD3<Float>,
      _ corner3: SIMD3<Float>,
      normal: SIMD3<Float>
    ) {
      let start = UInt32(positions.count)
      positions.append(contentsOf: [corner0, corner1, corner2, corner3])
      normals.append(contentsOf: Array(repeating: normal, count: 4))
      textureCoordinates.append(contentsOf: [
        SIMD2<Float>(0, 1), SIMD2<Float>(1, 1),
        SIMD2<Float>(0, 0), SIMD2<Float>(1, 0)
      ])
      indices.append(contentsOf: [
        start, start + 2, start + 1,
        start + 1, start + 2, start + 3,
        start, start + 1, start + 2,
        start + 1, start + 3, start + 2
      ])
    }

    for row in stride(from: 0, to: gridHeight, by: step) {
      for column in stride(from: 0, to: gridWidth, by: step) {
        let value = min(max(values[row * gridWidth + column], 0), 1)
        let density = pow(smoothstep(0.36, 0.90, value), 1.55) * densityScale
        var hash = UInt32(truncatingIfNeeded: row &* 73_856_093)
          ^ UInt32(truncatingIfNeeded: column &* 19_349_663)
          ^ seed &* 83_492_791
        hash ^= hash >> 13
        hash &*= 1_274_126_177
        hash ^= hash >> 16
        let random = Float(hash & 0x00FF_FFFF) / Float(0x00FF_FFFF)
        guard density > 0.045, random <= density else { continue }

        var center = Regional3DMapDomain.position(
          latitude: latitudeForRow(row),
          longitude: longitudeForColumn(column)
        )
        let jitterX = Float((hash >> 8) & 0xFF) / 255 - 0.5
        let jitterZ = Float((hash >> 16) & 0xFF) / 255 - 0.5
        center.x += jitterX * spacingX * 0.38
        center.y += jitterZ * spacingZ * 0.38
        let aspectRandom = Float((hash >> 8) & 0xFF) / 255
        let phaseRandom = Float((hash >> 16) & 0xFF) / 255
        let rotation = phaseRandom * .pi * 2
        let radiusX = visualSpacingX * (0.78 + value * 0.34)
          * (0.90 + aspectRandom * 0.20) * horizontalScale
        let radiusZ = visualSpacingZ * (0.78 + value * 0.34)
          * (1.08 - aspectRandom * 0.16) * horizontalScale
        let bottom = baseHeight + value * lift * altitudeSignalScale
        let desiredHeight = lift * (0.40 + value * 0.72) * (0.92 + phaseRandom * 0.16)
        let cloudHeight = max(min(desiredHeight, min(radiusX, radiusZ) * heightAspect), 0.006)
        // A closed solid cloudlet exposes a polygon fan when viewed from below.
        // Layer soft, textured cross-planes instead: two vertical planes preserve
        // volume at oblique angles and one horizontal plane keeps the satellite
        // silhouette when the camera is still above the cloud field.
        for lobeIndex in 0..<3 {
          let lobeScale: Float = switch lobeIndex {
          case 0: 1
          case 1: 0.84
          default: 0.70
          }
          let lobePhase = rotation + Float(lobeIndex) * 2.17
          let offsetScale: Float = switch lobeIndex {
          case 0: 0
          case 1: 0.30
          default: 0.38
          }
          let lobeCenter = SIMD2<Float>(
            center.x + cos(lobePhase) * radiusX * offsetScale,
            center.y + sin(lobePhase) * radiusZ * offsetScale
          )
          let halfWidth = radiusX * lobeScale
          let halfDepth = radiusZ * lobeScale
          let lobeBottom = bottom + cloudHeight * (lobeIndex == 0 ? 0 : 0.06 * Float(lobeIndex))
          let lobeHeightScale: Float = switch lobeIndex {
          case 0: 1
          case 1: 0.78
          default: 0.64
          }
          let lobeTop = lobeBottom + cloudHeight * lobeHeightScale
          let axisX = SIMD2<Float>(cos(lobePhase), sin(lobePhase))
          let axisZ = SIMD2<Float>(-axisX.y, axisX.x)

          for (axis, width) in [(axisX, halfWidth), (axisZ, halfDepth)] {
            let offset = axis * width
            let normal = simd_normalize(SIMD3<Float>(-axis.y, 0, axis.x))
            appendSoftQuad(
              SIMD3<Float>(lobeCenter.x - offset.x, lobeBottom, lobeCenter.y - offset.y),
              SIMD3<Float>(lobeCenter.x + offset.x, lobeBottom, lobeCenter.y + offset.y),
              SIMD3<Float>(lobeCenter.x - offset.x, lobeTop, lobeCenter.y - offset.y),
              SIMD3<Float>(lobeCenter.x + offset.x, lobeTop, lobeCenter.y + offset.y),
              normal: normal
            )
          }

          let horizontalHeight = lobeBottom + (lobeTop - lobeBottom) * 0.58
          let xOffset = axisX * halfWidth * 0.88
          let zOffset = axisZ * halfDepth * 0.88
          appendSoftQuad(
            SIMD3<Float>(
              lobeCenter.x - xOffset.x - zOffset.x,
              horizontalHeight,
              lobeCenter.y - xOffset.y - zOffset.y
            ),
            SIMD3<Float>(
              lobeCenter.x + xOffset.x - zOffset.x,
              horizontalHeight,
              lobeCenter.y + xOffset.y - zOffset.y
            ),
            SIMD3<Float>(
              lobeCenter.x - xOffset.x + zOffset.x,
              horizontalHeight,
              lobeCenter.y - xOffset.y + zOffset.y
            ),
            SIMD3<Float>(
              lobeCenter.x + xOffset.x + zOffset.x,
              horizontalHeight,
              lobeCenter.y + xOffset.y + zOffset.y
            ),
            normal: SIMD3<Float>(0, 1, 0)
          )
        }
      }
    }
    guard !indices.isEmpty else { return nil }

    var descriptor = MeshDescriptor(name: "RegionalDenseCloud")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(textureCoordinates)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makeDenseCloudMaterial(
    color: SIMD3<Float>,
    opacity: Float = 0.92
  ) -> UnlitMaterial {
    var material = UnlitMaterial()
    let tint = UIColor(
      red: CGFloat(color.x),
      green: CGFloat(color.y),
      blue: CGFloat(color.z),
      alpha: CGFloat(min(max(opacity, 0.10), 1))
    )
    if let texture = Self.cloudToneTexture {
      material.color = .init(tint: tint, texture: MaterialParameters.Texture(texture))
    } else {
      material.color = .init(tint: tint)
    }
    material.blending = .transparent(opacity: 1.0)
    return material
  }

  private func makeCloudMaterial(
    color: SIMD3<Float>,
    opacity: Float = 0.94
  ) -> UnlitMaterial {
    var material = UnlitMaterial()
    let tint = UIColor(
      red: CGFloat(color.x),
      green: CGFloat(color.y),
      blue: CGFloat(color.z),
      alpha: CGFloat(min(max(opacity, 0.08), 1))
    )
    if let texture = Self.cloudToneTexture {
      material.color = .init(tint: tint, texture: MaterialParameters.Texture(texture))
    } else {
      material.color = .init(tint: tint)
    }
    material.blending = .transparent(opacity: 1.0)
    return material
  }

  private func makePrecipitationCurtainMesh() -> MeshResource? {
    guard frame.precipitationMMH.count == frame.width * frame.height else { return nil }
    let step = max(quality.meshStep * 2, 4)
    let fields = frame.verticalCloudFields
    let hasWind = fields?.isCompatible(count: frame.width * frame.height) == true
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var textureCoordinates: [SIMD2<Float>] = []
    var indices: [UInt32] = []

    func appendCurtain(
      bottomCenter: SIMD3<Float>,
      topCenter: SIMD3<Float>,
      horizontal: SIMD3<Float>,
      normal: SIMD3<Float>
    ) {
      let start = UInt32(positions.count)
      positions.append(contentsOf: [
        bottomCenter - horizontal,
        bottomCenter + horizontal,
        topCenter - horizontal,
        topCenter + horizontal
      ])
      normals.append(contentsOf: Array(repeating: normal, count: 4))
      textureCoordinates.append(contentsOf: [
        SIMD2<Float>(0, 1), SIMD2<Float>(1, 1),
        SIMD2<Float>(0, 0), SIMD2<Float>(1, 0)
      ])
      indices.append(contentsOf: [
        start, start + 2, start + 1,
        start + 1, start + 2, start + 3,
        start, start + 1, start + 2,
        start + 1, start + 3, start + 2
      ])
    }

    for row in stride(from: 0, to: frame.height, by: step) {
      for column in stride(from: 0, to: frame.width, by: step) {
        let gridIndex = row * frame.width + column
        let intensity = frame.precipitationMMH[gridIndex]
        guard intensity >= 0.30 else { continue }
        let latitude = frame.latitude(forRow: row)
        let longitude = frame.longitude(forColumn: column)
        let point = Regional3DMapDomain.position(latitude: latitude, longitude: longitude)
        let terrainBase = (terrainGrid?.worldHeight(
          latitude: latitude,
          longitude: longitude
        ) ?? 0) / max(verticalScale.multiplier, 1)
        let bottomHeight = terrainBase + 0.0012
        let topHeight: Float = 0.0215
        guard topHeight - bottomHeight >= 0.0025 else { continue }

        let rainSignal = min(max(log2(1 + intensity) / 4.5, 0), 1)
        let halfWidth = 0.0045 + rainSignal * 0.0075
        let jitterX = sin(Float(row * 17 + column * 31)) * 0.0025
        let jitterZ = cos(Float(row * 29 - column * 13)) * 0.0025
        let center = SIMD3<Float>(point.x + jitterX, 0, point.y + jitterZ)
        var windOffset = SIMD2<Float>(repeating: 0)
        if hasWind, let fields {
          let u = fields.uWind700[gridIndex]
          let v = fields.vWind700[gridIndex]
          let speed = hypot(u, v)
          if speed > 0.5 {
            windOffset = SIMD2<Float>(u / speed, -v / speed)
              * min(max(speed / 30, 0), 1) * 0.004
          }
        }
        let bottom = SIMD3<Float>(center.x, bottomHeight, center.z)
        let top = SIMD3<Float>(
          center.x - windOffset.x,
          topHeight,
          center.z - windOffset.y
        )
        appendCurtain(
          bottomCenter: bottom,
          topCenter: top,
          horizontal: SIMD3<Float>(halfWidth, 0, 0),
          normal: SIMD3<Float>(0, 0, 1)
        )
        appendCurtain(
          bottomCenter: bottom,
          topCenter: top,
          horizontal: SIMD3<Float>(0, 0, halfWidth),
          normal: SIMD3<Float>(1, 0, 0)
        )
      }
    }
    guard !indices.isEmpty else { return nil }
    var descriptor = MeshDescriptor(name: "RegionalPrecipitationCurtain")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(textureCoordinates)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makePrecipitationMesh(phase: Float) -> MeshResource? {
    guard frame.precipitationMMH.count == frame.width * frame.height else { return nil }
    let step = max(quality.meshStep * 2, 3)
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var indices: [UInt32] = []
    let fields = frame.verticalCloudFields
    let hasWind = fields?.isCompatible(count: frame.width * frame.height) == true

    func random(_ row: Int, _ column: Int, _ salt: Int) -> Float {
      var value = UInt32(truncatingIfNeeded: row &* 73_856_093)
      value ^= UInt32(truncatingIfNeeded: column &* 19_349_663)
      value ^= UInt32(truncatingIfNeeded: salt &* 83_492_791)
      value ^= UInt32(max(phase, 0) * 10_007)
      value = (value ^ (value >> 16)) &* 2_246_822_519
      value = (value ^ (value >> 13)) &* 3_266_489_917
      value ^= value >> 16
      return Float(value & 0x00FF_FFFF) / Float(0x0100_0000)
    }

    func addStreak(
      center: SIMD2<Float>,
      baseHeight: Float,
      length: Float,
      halfWidth: Float,
      windOffset: SIMD2<Float>
    ) {
      let bottom = SIMD3<Float>(center.x, baseHeight, center.y)
      let top = SIMD3<Float>(
        center.x - windOffset.x,
        baseHeight + length,
        center.y - windOffset.y
      )
      let start = UInt32(positions.count)
      positions.append(contentsOf: [
        bottom + SIMD3<Float>(-halfWidth, 0, 0),
        bottom + SIMD3<Float>(halfWidth, 0, 0),
        top + SIMD3<Float>(-halfWidth, 0, 0),
        top + SIMD3<Float>(halfWidth, 0, 0),
        bottom + SIMD3<Float>(0, 0, -halfWidth),
        bottom + SIMD3<Float>(0, 0, halfWidth),
        top + SIMD3<Float>(0, 0, -halfWidth),
        top + SIMD3<Float>(0, 0, halfWidth)
      ])
      normals.append(contentsOf: Array(repeating: SIMD3<Float>(0, 0, 1), count: 4))
      normals.append(contentsOf: Array(repeating: SIMD3<Float>(1, 0, 0), count: 4))
      indices.append(contentsOf: [
        start, start + 2, start + 1, start + 1, start + 2, start + 3,
        start + 4, start + 6, start + 5, start + 5, start + 6, start + 7
      ])
    }

    for row in stride(from: 0, to: frame.height, by: step) {
      for column in stride(from: 0, to: frame.width, by: step) {
        let gridIndex = row * frame.width + column
        let intensity = frame.precipitationMMH[gridIndex]
        guard intensity >= 0.18 else { continue }
        let latitude = frame.latitude(forRow: row)
        let longitude = frame.longitude(forColumn: column)
        let point = Regional3DMapDomain.position(latitude: latitude, longitude: longitude)
        let terrainBase = (terrainGrid?.worldHeight(latitude: latitude, longitude: longitude) ?? 0)
          / max(verticalScale.multiplier, 1)
        let rainSignal = min(max(log2(1 + intensity) / 4.5, 0), 1)
        let streakCount = 2 + Int((rainSignal * 3).rounded(.down))
        let u = hasWind ? fields?.uWind700[gridIndex] ?? 0 : 0
        let v = hasWind ? fields?.vWind700[gridIndex] ?? 0 : 0
        let speed = hypot(u, v)
        let windSignal = min(max((speed - 5) / 25, 0), 1)
        let windDirection = speed > 0.5
          ? SIMD2<Float>(u / speed, -v / speed)
          : .zero
        let windOffset = windDirection * (0.0008 + windSignal * 0.0042)
        // Keep every streak below the raised rendered cloud underside instead
        // of an unrelated pressure-level estimate.
        let visibleCloudUnderside: Float = 0.022

        for streakIndex in 0..<streakCount {
          let salt = streakIndex + Int(phase * 17)
          let jitterX = (random(row, column, salt * 5 + 1) - 0.5) * 0.016
          let jitterY = (random(row, column, salt * 5 + 2) - 0.5) * 0.014
          let desiredLength = 0.0038 + rainSignal * 0.0042 + windSignal * 0.0012
          let minimumBottom = terrainBase + 0.002
          let availableHeight = visibleCloudUnderside - minimumBottom - 0.001
          guard availableHeight >= 0.0025 else { continue }
          let length = min(desiredLength, availableHeight)
          let maximumBottom = max(
            visibleCloudUnderside - length - 0.001,
            minimumBottom
          )
          let baseHeight = minimumBottom
            + random(row, column, salt * 5 + 3) * (maximumBottom - minimumBottom)
          let halfWidth = 0.00010 + rainSignal * 0.00013
          addStreak(
            center: SIMD2<Float>(point.x + jitterX, point.y + jitterY),
            baseHeight: baseHeight,
            length: length,
            halfWidth: halfWidth,
            windOffset: windOffset
          )
        }
      }
    }
    guard !indices.isEmpty else { return nil }
    var descriptor = MeshDescriptor(name: "RegionalPrecipitation")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func precipitationAnimationMetrics() -> (
    horizontalDrift: SIMD2<Float>,
    fallDistance: Float,
    cyclesPerSecond: Float
  ) {
    guard let fields = frame.verticalCloudFields,
          fields.isCompatible(count: frame.width * frame.height),
          frame.precipitationMMH.count == frame.width * frame.height else {
      return (.zero, 0.007, 0.82)
    }
    var weightedWind = SIMD2<Float>(repeating: 0)
    var weight: Float = 0
    var maximumRain: Float = 0
    var maximumWind: Float = 0
    for index in frame.precipitationMMH.indices {
      let rain = frame.precipitationMMH[index]
      guard rain >= 0.18 else { continue }
      let localWeight = min(max(log2(1 + rain), 0.1), 4)
      let u = fields.uWind700[index]
      let v = fields.vWind700[index]
      weightedWind += SIMD2<Float>(u, -v) * localWeight
      weight += localWeight
      maximumRain = max(maximumRain, rain)
      maximumWind = max(maximumWind, hypot(u, v))
    }
    guard weight > 0 else { return (.zero, 0.007, 0.82) }
    let average = weightedWind / weight
    let speed = simd_length(average)
    let direction = speed > 0.5 ? average / speed : .zero
    let windSignal = min(max((maximumWind - 5) / 25, 0), 1)
    let rainSignal = min(max(log2(1 + maximumRain) / 5, 0), 1)
    return (
      horizontalDrift: direction * (0.0006 + windSignal * 0.0024),
      fallDistance: 0.006 + rainSignal * 0.003,
      cyclesPerSecond: 0.78 + rainSignal * 0.42 + windSignal * 0.35
    )
  }

  private func makeRainMaterial() -> PhysicallyBasedMaterial? {
    var material = PhysicallyBasedMaterial()
    material.baseColor = .init(tint: UIColor(
      red: 0.58,
      green: 0.66,
      blue: 0.70,
      alpha: 0.50
    ))
    material.emissiveColor = .init(color: UIColor(
      red: 0.055,
      green: 0.070,
      blue: 0.078,
      alpha: 1
    ))
    material.roughness = 1.0
    material.metallic = 0.0
    material.blending = .transparent(opacity: isDemoWeather ? 0.62 : 0.48)
    return material
  }

  private func makeRainCurtainMaterial() -> PhysicallyBasedMaterial? {
    guard let texture = Self.rainCurtainTexture else { return nil }
    var material = PhysicallyBasedMaterial()
    material.baseColor = .init(
      tint: UIColor(red: 0.70, green: 0.74, blue: 0.76, alpha: 0.68),
      texture: MaterialParameters.Texture(texture)
    )
    material.roughness = 1.0
    material.metallic = 0.0
    material.blending = .transparent(opacity: isDemoWeather ? 0.78 : 0.62)
    return material
  }

  private func makeMapMesh(
    excluding terrainGrid: Regional3DTerrainGrid?
  ) -> MeshResource? {
    let halfWidth = Regional3DMapDomain.planeWidth * 0.5
    let halfDepth = Regional3DMapDomain.planeDepth * 0.5
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var textureCoordinates: [SIMD2<Float>] = []
    var indices: [UInt32] = []

    func appendQuad(minX: Float, maxX: Float, minZ: Float, maxZ: Float) {
      guard maxX - minX > 0.000_001, maxZ - minZ > 0.000_001 else { return }
      let start = UInt32(positions.count)
      positions.append(contentsOf: [
        SIMD3<Float>(minX, 0, minZ),
        SIMD3<Float>(maxX, 0, minZ),
        SIMD3<Float>(minX, 0, maxZ),
        SIMD3<Float>(maxX, 0, maxZ)
      ])
      normals.append(contentsOf: Array(repeating: SIMD3<Float>(0, 1, 0), count: 4))
      textureCoordinates.append(contentsOf: [
        SIMD2<Float>(minX / Regional3DMapDomain.planeWidth + 0.5,
                     0.5 - minZ / Regional3DMapDomain.planeDepth),
        SIMD2<Float>(maxX / Regional3DMapDomain.planeWidth + 0.5,
                     0.5 - minZ / Regional3DMapDomain.planeDepth),
        SIMD2<Float>(minX / Regional3DMapDomain.planeWidth + 0.5,
                     0.5 - maxZ / Regional3DMapDomain.planeDepth),
        SIMD2<Float>(maxX / Regional3DMapDomain.planeWidth + 0.5,
                     0.5 - maxZ / Regional3DMapDomain.planeDepth)
      ])
      indices.append(contentsOf: [start, start + 2, start + 1, start + 1, start + 2, start + 3])
    }

    if let terrainGrid {
      let northWest = Regional3DMapDomain.position(
        latitude: terrainGrid.northLatitude,
        longitude: terrainGrid.westLongitude
      )
      let southEast = Regional3DMapDomain.position(
        latitude: terrainGrid.southLatitude,
        longitude: terrainGrid.eastLongitude
      )
      let minX = min(max(northWest.x, -halfWidth), halfWidth)
      let maxX = min(max(southEast.x, -halfWidth), halfWidth)
      let minZ = min(max(northWest.y, -halfDepth), halfDepth)
      let maxZ = min(max(southEast.y, -halfDepth), halfDepth)
      // Four non-overlapping strips preserve the rest of the western-Pacific
      // snapshot while leaving the complete DEM rectangle to one continuous
      // relief mesh (including its ocean cells).
      appendQuad(minX: -halfWidth, maxX: halfWidth, minZ: -halfDepth, maxZ: minZ)
      appendQuad(minX: -halfWidth, maxX: halfWidth, minZ: maxZ, maxZ: halfDepth)
      appendQuad(minX: -halfWidth, maxX: minX, minZ: minZ, maxZ: maxZ)
      appendQuad(minX: maxX, maxX: halfWidth, minZ: minZ, maxZ: maxZ)
    } else {
      appendQuad(minX: -halfWidth, maxX: halfWidth, minZ: -halfDepth, maxZ: halfDepth)
    }

    guard !indices.isEmpty else { return nil }
    var descriptor = MeshDescriptor(name: "WesternPacificMap")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(textureCoordinates)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makeLocalMapMesh(
    request: Regional3DLocalTerrainRequest
  ) -> MeshResource? {
    let northWest = Regional3DMapDomain.position(
      latitude: request.northLatitude,
      longitude: request.westLongitude
    )
    let southEast = Regional3DMapDomain.position(
      latitude: request.southLatitude,
      longitude: request.eastLongitude
    )
    var descriptor = MeshDescriptor(name: "RegionalLocalHybridMap")
    descriptor.positions = MeshBuffers.Positions([
      SIMD3<Float>(northWest.x, 0, northWest.y),
      SIMD3<Float>(southEast.x, 0, northWest.y),
      SIMD3<Float>(northWest.x, 0, southEast.y),
      SIMD3<Float>(southEast.x, 0, southEast.y)
    ])
    descriptor.normals = MeshBuffers.Normals(
      Array(repeating: SIMD3<Float>(0, 1, 0), count: 4)
    )
    descriptor.textureCoordinates = MeshBuffers.TextureCoordinates([
      SIMD2<Float>(0, 1), SIMD2<Float>(1, 1), SIMD2<Float>(0, 0), SIMD2<Float>(1, 0)
    ])
    descriptor.primitives = .triangles([0, 2, 1, 1, 2, 3])
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makeOrographicInfluenceMesh() -> MeshResource? {
    guard let terrainGrid,
          let fields = frame.verticalCloudFields,
          fields.isCompatible(count: frame.width * frame.height) else {
      return nil
    }
    let source = terrainGrid.refinementGrids.first ?? terrainGrid
    guard source.isValid else { return nil }

    struct Candidate {
      let latitude: Double
      let longitude: Double
      let direction: SIMD2<Float>
      let score: Float
    }

    func frameIndex(latitude: Double, longitude: Double) -> Int? {
      let latitudeSpan = frame.latitudeLast - frame.latitudeFirst
      let longitudeSpan = frame.longitudeLast - frame.longitudeFirst
      guard abs(latitudeSpan) > 0.000_001, abs(longitudeSpan) > 0.000_001 else { return nil }
      let rowPosition = (latitude - frame.latitudeFirst) / latitudeSpan * Double(frame.height - 1)
      let columnPosition = (longitude - frame.longitudeFirst) / longitudeSpan * Double(frame.width - 1)
      guard rowPosition >= 0,
            rowPosition <= Double(frame.height - 1),
            columnPosition >= 0,
            columnPosition <= Double(frame.width - 1) else {
        return nil
      }
      let row = min(max(Int(rowPosition.rounded()), 0), frame.height - 1)
      let column = min(max(Int(columnPosition.rounded()), 0), frame.width - 1)
      return row * frame.width + column
    }

    let step = max(max(source.width / 72, source.height / 78), 3)
    var candidates: [Candidate] = []
    for row in stride(from: step, to: source.height - step, by: step) {
      let latitude = source.latitude(forRow: row)
      for column in stride(from: step, to: source.width - step, by: step) {
        let longitude = source.longitude(forColumn: column)
        guard let centerElevation = source.ownElevationMeters(
          latitude: latitude,
          longitude: longitude
        ), centerElevation >= 120,
        let westElevation = source.ownElevationMeters(
          latitude: latitude,
          longitude: source.longitude(forColumn: column - step)
        ),
        let eastElevation = source.ownElevationMeters(
          latitude: latitude,
          longitude: source.longitude(forColumn: column + step)
        ),
        let northElevation = source.ownElevationMeters(
          latitude: source.latitude(forRow: row - step),
          longitude: longitude
        ),
        let southElevation = source.ownElevationMeters(
          latitude: source.latitude(forRow: row + step),
          longitude: longitude
        ),
        let index = frameIndex(latitude: latitude, longitude: longitude) else {
          continue
        }

        let u = fields.uWind700[index]
        let v = fields.vWind700[index]
        let windSpeed = hypot(u, v)
        guard windSpeed >= 4 else { continue }
        let eastwardRise = eastElevation - westElevation
        let northwardRise = northElevation - southElevation
        let relief = hypot(eastwardRise, northwardRise)
        guard relief >= 80 else { continue }
        let alignment = max(
          (u * eastwardRise + v * northwardRise) / max(windSpeed * relief, 0.001),
          0
        )
        let moisture = smoothstep(0.56, 0.92, fields.relativeHumidity700[index])
        let reliefSignal = smoothstep(100, 900, relief)
        let modelAscent = smoothstep(0.01, 0.32, -fields.verticalVelocity700[index])
        let score = alignment * moisture * reliefSignal * (0.82 + modelAscent * 0.18)
        guard score >= 0.16 else { continue }
        candidates.append(Candidate(
          latitude: latitude,
          longitude: longitude,
          direction: SIMD2<Float>(u / windSpeed, -v / windSpeed),
          score: score
        ))
      }
    }

    // Keep the diagnostic readable and inexpensive even on older devices.
    candidates.sort { $0.score > $1.score }
    let selected = candidates.prefix(180)
    guard !selected.isEmpty else { return nil }
    var positions: [SIMD3<Float>] = []
    var normals: [SIMD3<Float>] = []
    var indices: [UInt32] = []
    positions.reserveCapacity(selected.count * 3)
    normals.reserveCapacity(selected.count * 3)
    indices.reserveCapacity(selected.count * 6)

    for candidate in selected {
      let mapPosition = Regional3DMapDomain.position(
        latitude: candidate.latitude,
        longitude: candidate.longitude
      )
      let direction = candidate.direction
      let side = SIMD2<Float>(-direction.y, direction.x)
      let length = 0.012 + candidate.score * 0.025
      let width = 0.0035 + candidate.score * 0.0045
      let tail = mapPosition - direction * length * 0.45
      let head = mapPosition + direction * length * 0.55
      let height = terrainGrid.worldHeight(
        latitude: candidate.latitude,
        longitude: candidate.longitude
      ) + 0.0045
      let start = UInt32(positions.count)
      positions.append(contentsOf: [
        SIMD3<Float>(tail.x + side.x * width, height, tail.y + side.y * width),
        SIMD3<Float>(head.x, height + candidate.score * 0.005, head.y),
        SIMD3<Float>(tail.x - side.x * width, height, tail.y - side.y * width)
      ])
      normals.append(contentsOf: Array(repeating: SIMD3<Float>(0, 1, 0), count: 3))
      indices.append(contentsOf: [
        start, start + 1, start + 2,
        start, start + 2, start + 1
      ])
    }

    var descriptor = MeshDescriptor(name: "RegionalOrographicInfluenceEstimate")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makeWinterSnowCloudDiagnosisMeshes() -> (
    potential: MeshResource?,
    core: MeshResource?
  ) {
    guard let terrainGrid,
          let fields = frame.verticalCloudFields,
          fields.isCompatible(count: frame.width * frame.height),
          frame.totalCloud.count == frame.width * frame.height,
          frame.precipitationMMH.count == frame.width * frame.height else {
      return (nil, nil)
    }

    struct Candidate {
      let latitude: Double
      let longitude: Double
      let direction: SIMD2<Float>
      let score: Float
      let isCore: Bool
    }

    func coldAirSignal(index: Int) -> Float {
      if let temperature850 = frame.synopticFields?.temperature850K,
         temperature850.count == frame.width * frame.height {
        // Below about -6 C at 850 hPa strongly supports snow reaching the
        // Japanese mountain side; fade the signal toward +1 C.
        return 1 - smoothstep(267.15, 274.15, temperature850[index])
      }
      // ECMWF Open Data currently supplies the three pressure-level
      // temperatures used by the volume renderer, so use 700 hPa as a more
      // conservative cold-air proxy when 850 hPa is absent.
      return 1 - smoothstep(258.15, 267.15, fields.temperature700[index])
    }

    func terrainUpslopeSignal(
      latitude: Double,
      longitude: Double,
      u: Float,
      v: Float,
      windSpeed: Float
    ) -> Float {
      let offset = 0.22
      guard windSpeed >= 3,
            let west = terrainGrid.elevationMeters(latitude: latitude, longitude: longitude - offset),
            let east = terrainGrid.elevationMeters(latitude: latitude, longitude: longitude + offset),
            let south = terrainGrid.elevationMeters(latitude: latitude - offset, longitude: longitude),
            let north = terrainGrid.elevationMeters(latitude: latitude + offset, longitude: longitude) else {
        return 0
      }
      let eastwardRise = east - west
      let northwardRise = north - south
      let relief = hypot(eastwardRise, northwardRise)
      guard relief >= 45 else { return 0 }
      let alignment = max(
        (u * eastwardRise + v * northwardRise) / max(windSpeed * relief, 0.001),
        0
      )
      return alignment * smoothstep(60, 750, relief)
    }

    let rowStep = max(frame.height / 72, 1)
    let columnStep = max(frame.width / 92, 1)
    var candidates: [Candidate] = []
    for row in stride(from: 0, to: frame.height, by: rowStep) {
      let latitude = frame.latitude(forRow: row)
      guard (29.0...48.5).contains(latitude) else { continue }
      for column in stride(from: 0, to: frame.width, by: columnStep) {
        let longitude = frame.longitude(forColumn: column)
        guard (126.0...149.0).contains(longitude) else { continue }
        let index = row * frame.width + column
        let u = fields.uWind700[index]
        let v = fields.vWind700[index]
        let windSpeed = hypot(u, v)
        guard windSpeed >= 3 else { continue }

        let coldAir = coldAirSignal(index: index)
        let moisture = smoothstep(0.64, 0.94, fields.relativeHumidity700[index])
        let cloud = smoothstep(0.24, 0.84, max(frame.totalCloud[index], fields.cloudCover700[index]))
        let precipitation = smoothstep(0.03, 2.2, frame.precipitationMMH[index])
        let upslope = terrainUpslopeSignal(
          latitude: latitude,
          longitude: longitude,
          u: u,
          v: v,
          windSpeed: windSpeed
        )
        let ascent = smoothstep(0.01, 0.28, -fields.verticalVelocity700[index])
        let support = 0.52 + cloud * 0.28 + precipitation * 0.20
        let score = coldAir * moisture * support
        let coreScore = score * (0.54 + upslope * 0.34 + ascent * 0.12)
        guard score >= 0.27 else { continue }
        candidates.append(Candidate(
          latitude: latitude,
          longitude: longitude,
          direction: SIMD2<Float>(u / windSpeed, -v / windSpeed),
          score: score,
          isCore: coreScore >= 0.44 && (upslope >= 0.12 || precipitation >= 0.18)
        ))
      }
    }

    candidates.sort { $0.score > $1.score }
    let potentialCandidates = Array(candidates.prefix(220))
    let coreCandidates = Array(candidates.filter(\.isCore).prefix(120))

    func makeMesh(candidates: [Candidate], name: String, core: Bool) -> MeshResource? {
      guard !candidates.isEmpty else { return nil }
      var positions: [SIMD3<Float>] = []
      var normals: [SIMD3<Float>] = []
      var indices: [UInt32] = []
      positions.reserveCapacity(candidates.count * 6)
      normals.reserveCapacity(candidates.count * 6)
      indices.reserveCapacity(candidates.count * 12)

      for candidate in candidates {
        let center = Regional3DMapDomain.position(
          latitude: candidate.latitude,
          longitude: candidate.longitude
        )
        let direction = candidate.direction
        let side = SIMD2<Float>(-direction.y, direction.x)
        let length = (core ? 0.019 : 0.025) + candidate.score * (core ? 0.020 : 0.028)
        let width = (core ? 0.0065 : 0.0045) + candidate.score * (core ? 0.006 : 0.004)
        let height = terrainGrid.worldHeight(
          latitude: candidate.latitude,
          longitude: candidate.longitude
        ) + (core ? 0.009 : 0.006)
        let tail = center - direction * length * 0.58
        let tailShoulder = center - direction * length * 0.30
        let headShoulder = center + direction * length * 0.28
        let head = center + direction * length * 0.58
        let start = UInt32(positions.count)
        positions.append(contentsOf: [
          SIMD3<Float>(tail.x, height, tail.y),
          SIMD3<Float>(tailShoulder.x + side.x * width * 0.62, height, tailShoulder.y + side.y * width * 0.62),
          SIMD3<Float>(tailShoulder.x - side.x * width * 0.62, height, tailShoulder.y - side.y * width * 0.62),
          SIMD3<Float>(headShoulder.x + side.x * width, height, headShoulder.y + side.y * width),
          SIMD3<Float>(headShoulder.x - side.x * width, height, headShoulder.y - side.y * width),
          SIMD3<Float>(head.x, height, head.y)
        ])
        normals.append(contentsOf: Array(repeating: SIMD3<Float>(0, 1, 0), count: 6))
        indices.append(contentsOf: [
          start, start + 1, start + 2,
          start + 1, start + 3, start + 2,
          start + 2, start + 3, start + 4,
          start + 3, start + 5, start + 4
        ])
      }

      var descriptor = MeshDescriptor(name: name)
      descriptor.positions = MeshBuffers.Positions(positions)
      descriptor.normals = MeshBuffers.Normals(normals)
      descriptor.primitives = .triangles(indices)
      descriptor.materials = .allFaces(0)
      return try? MeshResource.generate(from: [descriptor])
    }

    return (
      makeMesh(
        candidates: potentialCandidates,
        name: "RegionalWinterSnowCloudPotential",
        core: false
      ),
      makeMesh(
        candidates: coreCandidates,
        name: "RegionalWinterSnowCloudCore",
        core: true
      )
    )
  }

  private func makeTerrainMesh(
    grid: Regional3DTerrainGrid,
    excludingLocalGrid localGrid: Regional3DTerrainGrid?
  ) -> MeshResource? {
    guard grid.isValid else { return nil }
    var positions: [SIMD3<Float>] = []
    var normals = [SIMD3<Float>](
      repeating: SIMD3<Float>(0, 1, 0),
      count: grid.width * grid.height
    )
    var textureCoordinates: [SIMD2<Float>] = []
    var indices: [UInt32] = []
    positions.reserveCapacity(grid.width * grid.height)
    textureCoordinates.reserveCapacity(grid.width * grid.height)
    indices.reserveCapacity((grid.width - 1) * (grid.height - 1) * 6)

    // Sample the refinement hierarchy onto one shared lattice. The previous
    // implementation emitted separate z7/z8/z9 surfaces; their unmatched
    // boundary vertices and the flat map underneath appeared as a second,
    // rectangular coastline when viewed obliquely.
    for row in 0..<grid.height {
      let latitude = grid.latitude(forRow: row)
      for column in 0..<grid.width {
        let longitude = grid.longitude(forColumn: column)
        let mapPosition = Regional3DMapDomain.position(latitude: latitude, longitude: longitude)
        let sample = grid.elevationMeters(latitude: latitude, longitude: longitude) ?? 0
        let elevation = sample.isFinite ? min(max(sample, 0), 4_500) : 0
        positions.append(SIMD3<Float>(
          mapPosition.x,
          elevation * Regional3DTerrainGrid.worldHeightScale,
          mapPosition.y
        ))
        textureCoordinates.append(SIMD2<Float>(
          mapPosition.x / Regional3DMapDomain.planeWidth + 0.5,
          0.5 - mapPosition.y / Regional3DMapDomain.planeDepth
        ))
      }
    }

    for row in 0..<grid.height {
      for column in 0..<grid.width {
        let left = positions[row * grid.width + max(column - 1, 0)]
        let right = positions[row * grid.width + min(column + 1, grid.width - 1)]
        let north = positions[max(row - 1, 0) * grid.width + column]
        let south = positions[min(row + 1, grid.height - 1) * grid.width + column]
        let normal = simd_cross(south - north, right - left)
        if simd_length_squared(normal) > 0.000_000_1 {
          normals[row * grid.width + column] = simd_normalize(normal)
        }
      }
    }

    for row in 0..<(grid.height - 1) {
      for column in 0..<(grid.width - 1) {
        let latitude = (grid.latitude(forRow: row) + grid.latitude(forRow: row + 1)) * 0.5
        let longitude = (grid.longitude(forColumn: column)
          + grid.longitude(forColumn: column + 1)) * 0.5
        if localGrid?.contains(latitude: latitude, longitude: longitude) == true {
          continue
        }
        let topLeft = UInt32(row * grid.width + column)
        let topRight = topLeft + 1
        let bottomLeft = topLeft + UInt32(grid.width)
        let bottomRight = bottomLeft + 1
        indices.append(contentsOf: [
          topLeft, bottomLeft, topRight,
          topRight, bottomLeft, bottomRight
        ])
      }
    }
    guard !indices.isEmpty else { return nil }
    var descriptor = MeshDescriptor(name: "RegionalGSITerrain")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(textureCoordinates)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makeLocalTerrainMesh(
    grid: Regional3DTerrainGrid,
    referenceGrid: Regional3DTerrainGrid?
  ) -> MeshResource? {
    guard grid.isValid else { return nil }
    var positions: [SIMD3<Float>] = []
    var normals = [SIMD3<Float>](
      repeating: SIMD3<Float>(0, 1, 0),
      count: grid.width * grid.height
    )
    var textureCoordinates: [SIMD2<Float>] = []
    var indices: [UInt32] = []
    positions.reserveCapacity(grid.width * grid.height)
    textureCoordinates.reserveCapacity(grid.width * grid.height)
    indices.reserveCapacity((grid.width - 1) * (grid.height - 1) * 6)

    for row in 0..<grid.height {
      let latitude = grid.latitude(forRow: row)
      for column in 0..<grid.width {
        let longitude = grid.longitude(forColumn: column)
        let mapPosition = Regional3DMapDomain.position(
          latitude: latitude,
          longitude: longitude
        )
        let localElevation = sanitizedTerrainElevation(
          grid: grid,
          row: row,
          column: column
        )
        let referenceElevation = referenceGrid?.elevationMeters(
          latitude: latitude,
          longitude: longitude
        ) ?? 0
        let elevation = max(localElevation, referenceElevation)
        positions.append(SIMD3<Float>(
          mapPosition.x,
          // Local flight imagery needs near-real relief. A smaller factor
          // avoids the sharp pyramid effect seen when the regional overview
          // exaggeration is inspected from only a few kilometres away.
          elevation * Regional3DTerrainGrid.worldHeightScale,
          mapPosition.y
        ))
        textureCoordinates.append(SIMD2<Float>(
          Float(column) / Float(max(grid.width - 1, 1)),
          1 - Float(row) / Float(max(grid.height - 1, 1))
        ))
      }
    }

    for row in 0..<grid.height {
      for column in 0..<grid.width {
        let left = positions[row * grid.width + max(column - 1, 0)]
        let right = positions[row * grid.width + min(column + 1, grid.width - 1)]
        let north = positions[max(row - 1, 0) * grid.width + column]
        let south = positions[min(row + 1, grid.height - 1) * grid.width + column]
        let normal = simd_cross(south - north, right - left)
        if simd_length_squared(normal) > 0.000_000_1 {
          normals[row * grid.width + column] = simd_normalize(normal)
        }
      }
    }

    func appendTriangle(_ first: Int, _ second: Int, _ third: Int) {
      // Keep ocean triangles in the local patch. Removing them left visible
      // polygon holes and stretched coast fragments when the camera pitched.
      indices.append(contentsOf: [UInt32(first), UInt32(second), UInt32(third)])
    }

    for row in 0..<(grid.height - 1) {
      for column in 0..<(grid.width - 1) {
        let topLeft = row * grid.width + column
        let topRight = topLeft + 1
        let bottomLeft = topLeft + grid.width
        let bottomRight = bottomLeft + 1
        appendTriangle(topLeft, bottomLeft, topRight)
        appendTriangle(topRight, bottomLeft, bottomRight)
      }
    }
    guard !indices.isEmpty else { return nil }
    var descriptor = MeshDescriptor(name: "RegionalLocalGSITerrain")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(textureCoordinates)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makeLocalTerrainOverlayMesh(
    request: Regional3DLocalTerrainRequest,
    referenceGrid: Regional3DTerrainGrid?
  ) -> MeshResource? {
    let dimensions = request.detailLevel == .close
      ? (width: 129, height: 113)
      : (width: 145, height: 129)
    var positions: [SIMD3<Float>] = []
    var normals = [SIMD3<Float>](
      repeating: SIMD3<Float>(0, 1, 0),
      count: dimensions.width * dimensions.height
    )
    var textureCoordinates: [SIMD2<Float>] = []
    var indices: [UInt32] = []
    positions.reserveCapacity(dimensions.width * dimensions.height)
    textureCoordinates.reserveCapacity(dimensions.width * dimensions.height)
    indices.reserveCapacity((dimensions.width - 1) * (dimensions.height - 1) * 6)

    for row in 0..<dimensions.height {
      let rowAmount = Double(row) / Double(max(dimensions.height - 1, 1))
      let latitude = request.northLatitude
        + (request.southLatitude - request.northLatitude) * rowAmount
      for column in 0..<dimensions.width {
        let columnAmount = Double(column) / Double(max(dimensions.width - 1, 1))
        let longitude = request.westLongitude
          + (request.eastLongitude - request.westLongitude) * columnAmount
        let point = Regional3DMapDomain.position(
          latitude: latitude,
          longitude: longitude
        )
        let elevation = min(max(
          referenceGrid?.elevationMeters(
            latitude: latitude,
            longitude: longitude
          ) ?? 0,
          0
        ), 4_500)
        positions.append(SIMD3<Float>(
          point.x,
          elevation * Regional3DTerrainGrid.worldHeightScale,
          point.y
        ))
        textureCoordinates.append(SIMD2<Float>(
          Float(column) / Float(max(dimensions.width - 1, 1)),
          1 - Float(row) / Float(max(dimensions.height - 1, 1))
        ))
      }
    }

    for row in 0..<dimensions.height {
      for column in 0..<dimensions.width {
        let index = row * dimensions.width + column
        let left = positions[row * dimensions.width + max(column - 1, 0)]
        let right = positions[row * dimensions.width + min(column + 1, dimensions.width - 1)]
        let north = positions[max(row - 1, 0) * dimensions.width + column]
        let south = positions[min(row + 1, dimensions.height - 1) * dimensions.width + column]
        let normal = simd_cross(south - north, right - left)
        if simd_length_squared(normal) > 0.000_000_1 {
          normals[index] = simd_normalize(normal)
        }
      }
    }

    for row in 0..<(dimensions.height - 1) {
      for column in 0..<(dimensions.width - 1) {
        let topLeft = UInt32(row * dimensions.width + column)
        let topRight = topLeft + 1
        let bottomLeft = topLeft + UInt32(dimensions.width)
        let bottomRight = bottomLeft + 1
        indices.append(contentsOf: [
          topLeft, bottomLeft, topRight,
          topRight, bottomLeft, bottomRight
        ])
      }
    }
    guard !indices.isEmpty else { return nil }
    var descriptor = MeshDescriptor(name: "RegionalLocalAppleImagery")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(normals)
    descriptor.textureCoordinates = MeshBuffers.TextureCoordinates(textureCoordinates)
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  /// Removes isolated invalid DEM samples without blurring genuine mountain
  /// chains. Cached grids created by older builds can contain a single corrupt
  /// source pixel, so sanitising only at download time is not sufficient.
  private func sanitizedTerrainElevation(
    grid: Regional3DTerrainGrid,
    row: Int,
    column: Int
  ) -> Float {
    let index = row * grid.width + column
    guard grid.elevationsMeters.indices.contains(index) else { return 0 }
    let raw = grid.elevationsMeters[index]
    var neighbours: [Float] = []
    neighbours.reserveCapacity(9)
    for sampleRow in max(row - 1, 0)...min(row + 1, grid.height - 1) {
      for sampleColumn in max(column - 1, 0)...min(column + 1, grid.width - 1) {
        let value = grid.elevationsMeters[sampleRow * grid.width + sampleColumn]
        if value.isFinite, (-500...5_000).contains(value) {
          neighbours.append(max(value, 0))
        }
      }
    }
    guard !neighbours.isEmpty else { return 0 }
    neighbours.sort()
    let median = neighbours[neighbours.count / 2]
    guard raw.isFinite, (-500...5_000).contains(raw) else { return median }
    let clamped = min(max(raw, 0), 4_500)
    let positiveNeighbourCount = neighbours.reduce(into: 0) { count, value in
      if value > 1 { count += 1 }
    }
    if clamped <= 0.5, median > 80, positiveNeighbourCount >= 6 {
      // Fill only an isolated no-data pixel well inside mountainous land.
      // Genuine coast/ocean samples have several zero neighbours and remain
      // at sea level.
      return median
    }
    return abs(clamped - median) > 900 ? median : clamped
  }

  private func makeCycloneMarkerMesh(
    candidate: RegionalTropicalCycloneCandidate
  ) -> MeshResource? {
    makeRingMarkerMesh(
      coordinate: CLLocationCoordinate2D(
        latitude: candidate.latitude,
        longitude: candidate.longitude
      ),
      innerRadius: isDemoWeather ? 0.018 : 0.034,
      outerRadius: isDemoWeather ? 0.025 : 0.043,
      height: isDemoWeather ? 0.016 : 0.055,
      name: "RegionalCycloneCandidateMarker"
    )
  }

  private func makeCurrentLocationMarkerMesh(
    coordinate: CLLocationCoordinate2D
  ) -> MeshResource? {
    makeRingMarkerMesh(
      coordinate: coordinate,
      innerRadius: 0.018,
      outerRadius: 0.027,
      height: 0.230,
      name: "RegionalCurrentLocationMarker"
    )
  }

  private func makeRingMarkerMesh(
    coordinate: CLLocationCoordinate2D,
    innerRadius: Float,
    outerRadius: Float,
    height: Float,
    name: String
  ) -> MeshResource? {
    let center = Regional3DMapDomain.position(
      latitude: coordinate.latitude,
      longitude: coordinate.longitude
    )
    let segments = 48
    var positions: [SIMD3<Float>] = []
    var indices: [UInt32] = []
    positions.reserveCapacity((segments + 1) * 2)
    indices.reserveCapacity(segments * 6)
    for segment in 0...segments {
      let angle = Float(segment) / Float(segments) * Float.pi * 2
      let direction = SIMD2<Float>(cos(angle), sin(angle))
      positions.append(SIMD3<Float>(
        center.x + direction.x * innerRadius,
        height,
        center.y + direction.y * innerRadius
      ))
      positions.append(SIMD3<Float>(
        center.x + direction.x * outerRadius,
        height,
        center.y + direction.y * outerRadius
      ))
    }
    for segment in 0..<segments {
      let inner = UInt32(segment * 2)
      let outer = inner + 1
      let nextInner = inner + 2
      let nextOuter = outer + 2
      indices.append(contentsOf: [inner, nextInner, outer, outer, nextInner, nextOuter])
    }
    var descriptor = MeshDescriptor(name: name)
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(
      Array(repeating: SIMD3<Float>(0, 1, 0), count: positions.count)
    )
    descriptor.primitives = .triangles(indices)
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makeCycloneBeaconMesh(
    candidate: RegionalTropicalCycloneCandidate
  ) -> MeshResource? {
    let center = Regional3DMapDomain.position(
      latitude: candidate.latitude,
      longitude: candidate.longitude
    )
    let radius: Float = 0.004
    let base: Float = 0.014
    let top: Float = 0.090
    let positions: [SIMD3<Float>] = [
      SIMD3<Float>(center.x - radius, base, center.y),
      SIMD3<Float>(center.x + radius, base, center.y),
      SIMD3<Float>(center.x - radius, top, center.y),
      SIMD3<Float>(center.x + radius, top, center.y),
      SIMD3<Float>(center.x, base, center.y - radius),
      SIMD3<Float>(center.x, base, center.y + radius),
      SIMD3<Float>(center.x, top, center.y - radius),
      SIMD3<Float>(center.x, top, center.y + radius)
    ]
    var descriptor = MeshDescriptor(name: "RegionalCycloneCenterBeacon")
    descriptor.positions = MeshBuffers.Positions(positions)
    descriptor.normals = MeshBuffers.Normals(
      Array(repeating: SIMD3<Float>(0, 1, 0), count: positions.count)
    )
    descriptor.primitives = .triangles([
      0, 2, 1, 1, 2, 3,
      0, 1, 2, 1, 3, 2,
      4, 6, 5, 5, 6, 7,
      4, 5, 6, 5, 7, 6
    ])
    descriptor.materials = .allFaces(0)
    return try? MeshResource.generate(from: [descriptor])
  }

  private func makeTexture(image: UIImage?, name: String) -> TextureResource? {
    guard let image = image?.cgImage else { return nil }
    return try? TextureResource.generate(
      from: image,
      withName: name,
      options: TextureResource.CreateOptions(semantic: .color)
    )
  }

  private func makeMapMaterial(texture: TextureResource?) -> PhysicallyBasedMaterial {
    // The wide map and the inset DEM share one continuous satellite image.
    // Giving only the DEM a lit PBR material changes the ocean colour at the
    // DEM bounds and exposes its rectangular footprint in oblique views.
    // Use the exact same response on both meshes; relief still reads through
    // the DEM normals, while flat water now crosses the seam without a tint
    // or exposure jump.
    makeTerrainMaterial(texture: texture)
  }

  private func makeTerrainMaterial(
    texture: TextureResource?,
    roughness: Float = 0.94
  ) -> PhysicallyBasedMaterial {
    var material = PhysicallyBasedMaterial()
    if let texture {
      material.baseColor = .init(tint: .white, texture: MaterialParameters.Texture(texture))
    } else {
      material.baseColor = .init(tint: UIColor(red: 0.34, green: 0.52, blue: 0.29, alpha: 1))
    }
    material.emissiveColor = .init(color: UIColor(white: 0.035, alpha: 1))
    if roughness < 0.9 {
      material.roughness = 0.82
    } else {
      material.roughness = 0.94
    }
    material.metallic = 0.0
    return material
  }

  private func makeLocalTerrainMaterial(
    texture: TextureResource?
  ) -> UnlitMaterial {
    var material = UnlitMaterial()
    if let texture {
      material.color = .init(
        tint: .white,
        texture: MaterialParameters.Texture(texture)
      )
    } else {
      material.color = .init(tint: UIColor.clear)
    }
    material.blending = .transparent(opacity: 1.0)
    return material
  }

  private func makeImage(pixels: [UInt8], width: Int, height: Int) -> CGImage? {
    guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
    return CGImage(
      width: width,
      height: height,
      bitsPerComponent: 8,
      bitsPerPixel: 32,
      bytesPerRow: width * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      // Callers provide straight RGBA bytes. Declaring them premultiplied
      // makes translucent cloud texels too white when RealityKit converts the
      // texture. `.last` matches the actual byte contract.
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue | CGBitmapInfo.byteOrder32Big.rawValue),
      provider: provider,
      decode: nil,
      shouldInterpolate: true,
      intent: .defaultIntent
    )
  }

  private func inferredConvectiveCloud(
    totalCloud: [Float],
    precipitation: [Float],
    width: Int,
    height: Int
  ) -> [Float] {
    guard totalCloud.count == width * height else { return [] }
    let hasPrecipitation = precipitation.count == totalCloud.count
    var result = [Float](repeating: 0, count: totalCloud.count)
    for row in 0..<height {
      for column in 0..<width {
        let index = row * width + column
        let cloud = min(max(totalCloud[index], 0), 1)
        let left = totalCloud[row * width + max(column - 1, 0)]
        let right = totalCloud[row * width + min(column + 1, width - 1)]
        let up = totalCloud[max(row - 1, 0) * width + column]
        let down = totalCloud[min(row + 1, height - 1) * width + column]
        let localContrast = min(abs(right - left) + abs(down - up), 1)
        let rain = hasPrecipitation ? precipitation[index] : 0
        let rainSignal = smoothstep(0.25, 8.0, rain)
        let denseCloud = smoothstep(0.66, 0.98, cloud)
        // Dense total-cloud cover alone does not establish convection. Gate
        // the relief overlay with model precipitation so it cannot add a
        // second white sheet across widespread non-convective cloud.
        let rainSupportedCloud = denseCloud * rainSignal
        result[index] = min(max(
          rainSupportedCloud * 0.72
            + rainSignal * 0.18
            + localContrast * rainSignal * 0.10,
          0
        ), 1)
      }
    }
    return smoothCloudValues(result, width: width, height: height)
  }

  private func combinedCloudTopCanopy(
    total: [Float],
    low: [Float],
    middle: [Float],
    high: [Float]
  ) -> [Float] {
    guard total.count == low.count,
          total.count == middle.count,
          total.count == high.count else {
      return total
    }
    return total.indices.map { index in
      let totalValue = min(max(total[index], 0), 1)
      let lowValue = min(max(low[index], 0), 1)
      let middleValue = min(max(middle[index], 0), 1)
      let highValue = min(max(high[index], 0), 1)
      // TCDC defines horizontal cloud coverage in both renderers. Layer fields
      // only modulate how strongly the cloud top is expressed. Taking the max
      // of independently thresholded layers enlarged RealityKit cloud areas
      // relative to Metal even though both displayed the same model frame.
      let cloudTop = max(lowValue * 0.45, max(middleValue * 0.72, highValue))
      return totalValue * (0.72 + cloudTop * 0.28)
    }
  }

  private func totalCloudOpticalProminence(_ values: [Float]) -> [Float] {
    values.map { rawValue in
      let value = min(max(rawValue, 0), 1)
      return pow(smoothstep(0.24, 0.92, value), 1.18)
    }
  }

  private func layerWeightedCanopyWind() -> (u: [Float], v: [Float])? {
    let count = frame.width * frame.height
    guard count > 0,
          frame.lowCloud.count == count,
          frame.middleCloud.count == count,
          frame.highCloud.count == count,
          let fields = frame.verticalCloudFields,
          fields.isCompatible(count: count) else {
      return nil
    }
    var u = [Float](repeating: 0, count: count)
    var v = [Float](repeating: 0, count: count)
    for index in 0..<count {
      let lowWeight = min(max(frame.lowCloud[index], 0), 1) * 0.52
      let middleWeight = min(max(frame.middleCloud[index], 0), 1) * 0.78
      let highWeight = min(max(frame.highCloud[index], 0), 1)
      let totalWeight = lowWeight + middleWeight + highWeight
      guard totalWeight > 0.001 else {
        u[index] = fields.uWind500[index]
        v[index] = fields.vWind500[index]
        continue
      }
      u[index] = (
        fields.uWind700[index] * lowWeight
          + fields.uWind500[index] * middleWeight
          + fields.uWind300[index] * highWeight
      ) / totalWeight
      v[index] = (
        fields.vWind700[index] * lowWeight
          + fields.vWind500[index] * middleWeight
          + fields.vWind300[index] * highWeight
      ) / totalWeight
    }
    return (u, v)
  }

  private func layeredCloudOpticalProminence(
    total: [Float],
    low: [Float],
    middle: [Float],
    high: [Float]
  ) -> [Float] {
    guard total.count == low.count,
          total.count == middle.count,
          total.count == high.count else {
      return totalCloudOpticalProminence(total)
    }
    return total.indices.map { index in
      let totalCoverage = pow(
        smoothstep(0.24, 0.92, min(max(total[index], 0), 1)),
        1.18
      )
      let lowProminence = pow(
        smoothstep(0.18, 0.90, min(max(low[index], 0), 1)),
        1.18
      )
      let middleProminence = pow(
        smoothstep(0.28, 0.93, min(max(middle[index], 0), 1)),
        1.28
      ) * 0.72
      let highProminence = pow(
        smoothstep(0.44, 0.98, min(max(high[index], 0), 1)),
        1.42
      ) * 0.42
      return totalCoverage * max(lowProminence, max(middleProminence, highProminence))
    }
  }

  private func pressureAwareCloudTopGeometry(
    coverage: [Float],
    fields: RegionalVerticalCloudFields?
  ) -> [Float] {
    guard let fields, fields.isCompatible(count: coverage.count) else {
      return coverage
    }
    return coverage.indices.map { index in
      let cloud = min(max(coverage[index], 0), 1)
      let lowMoisture = smoothstep(0.56, 0.92, fields.relativeHumidity700[index])
      let middleMoisture = smoothstep(0.52, 0.90, fields.relativeHumidity500[index])
      let highMoisture = smoothstep(0.48, 0.86, fields.relativeHumidity300[index])
      let cloudTop = max(
        lowMoisture * 0.52,
        max(middleMoisture * 0.74, highMoisture)
      )
      return cloud * (0.46 + cloudTop * 0.54)
    }
  }

  private func forecastCanopyMask(
    _ values: [Float],
    width: Int,
    height: Int,
    seed: UInt32
  ) -> [Float] {
    guard values.count == width * height else { return values.map(forecastCanopyValue) }
    return values.indices.map { index in
      let row = index / width
      let column = index % width
      let raw = min(max(values[index], 0), 1)
      let left = values[row * width + max(column - 1, 0)]
      let right = values[row * width + min(column + 1, width - 1)]
      let up = values[max(row - 1, 0) * width + column]
      let down = values[min(row + 1, height - 1) * width + column]
      let localMean = (left + right + up + down) * 0.25
      let modelStructure = smoothstep(-0.18, 0.18, raw - localMean)
      // Derive texture from the changing model field, not from a fixed screen
      // pattern. This keeps forecast motion meteorological and reproducible.
      return forecastCanopyValue(raw) * (0.54 + modelStructure * 0.46)
    }
  }

  private func forecastCanopyValue(_ rawValue: Float) -> Float {
    let value = min(max(rawValue, 0), 1)
    let coverage = pow(smoothstep(0.42, 0.86, value), 1.35)
    return min(coverage * (0.24 + value * 0.76), 0.94)
  }

  private func convectiveCanopyMask(_ values: [Float]) -> [Float] {
    values.map {
      let value = min(max($0, 0), 1)
      return pow(smoothstep(0.30, 0.80, value), 1.35)
    }
  }

  private func denseCloudMask(_ values: [Float]) -> [Float] {
    values.map { smoothstep(0.48, 0.94, min(max($0, 0), 1)) }
  }

  private func smoothCloudValues(_ values: [Float], width: Int, height: Int) -> [Float] {
    guard values.count == width * height else { return values }
    var current = values
    let passes = quality == .light ? 1 : 2
    for _ in 0..<passes {
      var next = current
      for row in 0..<height {
        for column in 0..<width {
          var sum: Float = 0
          var count: Float = 0
          for y in max(row - 1, 0)...min(row + 1, height - 1) {
            for x in max(column - 1, 0)...min(column + 1, width - 1) {
              sum += current[y * width + x]
              count += 1
            }
          }
          next[row * width + column] = sum / max(count, 1)
        }
      }
      current = next
    }
    return current
  }

  private func smoothstep(_ edge0: Float, _ edge1: Float, _ value: Float) -> Float {
    let t = min(max((value - edge0) / max(edge1 - edge0, 0.0001), 0), 1)
    return t * t * (3 - 2 * t)
  }
}
