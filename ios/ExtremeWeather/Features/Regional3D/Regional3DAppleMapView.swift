import MapKit
import SwiftUI

struct Regional3DAppleMapTarget: Identifiable {
  let id = UUID()
  let title: String
  let coordinate: CLLocationCoordinate2D
  let distance: CLLocationDistance
  let pitch: CGFloat
  let heading: CLLocationDirection
}

struct Regional3DHybridCameraHandoff {
  let id = UUID()
  let coordinate: CLLocationCoordinate2D
  let distance: CLLocationDistance
  let pitch: CGFloat
  let heading: CLLocationDirection
}

struct Regional3DAppleAtmosphereField {
  let width: Int
  let height: Int
  let mapRect: MKMapRect
  let cloudSignal: [UInt8]
  let rainSignal: [UInt8]
}

private struct Regional3DAppleProjectedAtmosphereCell {
  let cloudPoint: CGPoint
  let groundPoint: CGPoint
  let radius: CGFloat
  let cloudSignal: Float
  let rainSignal: Float
  let seed: Float
  let depthAmount: CGFloat
}

/// A compact, immutable weather texture for MapKit's custom overlay renderer.
/// MapKit owns the terrain and labels; this layer only drapes the current
/// cloud/precipitation analysis over that native 3D surface.
struct Regional3DAppleWeatherPayload: Identifiable {
  let id = UUID()
  let cloudImage: CGImage?
  let rainImage: CGImage?
  let atmosphereField: Regional3DAppleAtmosphereField
  let mapRect: MKMapRect
  let sourceText: String
  let validTime: Date
  let maximumPrecipitationMMH: Float
  let observationValidTime: Date?
  let precipitationValidTime: Date?
  let modelValidTime: Date
  let nowcastFrame: RadarFrame?
  let nowcastAlpha: CGFloat
  let hasCloudLayer: Bool
  let hasRainLayer: Bool
  let frame: RegionalWeatherFrame
  let jmaSurfaceChart: Regional3DJMAWeatherChart?
  let initialSynopticOverlay: Regional3DSynopticOverlay
  let initialSynopticImage: CGImage?

  @MainActor
  static func make(
    frame: RegionalWeatherFrame,
    observation: RegionalHimawariObservation?,
    nowcast: RegionalJMANowcastObservation?,
    observationWeight: Float,
    showsClouds: Bool,
    showsPrecipitation: Bool,
    synopticOverlay: Regional3DSynopticOverlay,
    jmaSurfaceChart: Regional3DJMAWeatherChart?
  ) -> Regional3DAppleWeatherPayload? {
    // Render at twice the model-grid resolution. Bilinear field sampling plus
    // the denser texture prevents individual 0.25-degree cells from appearing
    // as detached squares when Apple Maps is zoomed or pitched.
    let width = 562
    let height = 442
    let overlayMapRect = Regional3DMapDomain.mapRect
    var cloudPixels = [UInt8](repeating: 0, count: width * height * 4)
    var rainPixels = [UInt8](repeating: 0, count: width * height * 4)
    var cloudField = [Float](repeating: 0, count: width * height)
    var rainField = [Float](repeating: 0, count: width * height)
    var hasCloudPixels = false
    var hasRainPixels = false
    let weight = min(max(observationWeight, 0), 1)
    let usesNowcast = showsPrecipitation && nowcast != nil && weight > 0.05
    var maximumPrecipitationMMH: Float = 0

    func bilinearSample(
      _ values: [Float],
      width: Int,
      height: Int,
      rowPosition: Double,
      columnPosition: Double
    ) -> Float {
      let row0 = min(max(Int(floor(rowPosition)), 0), height - 1)
      let column0 = min(max(Int(floor(columnPosition)), 0), width - 1)
      let row1 = min(row0 + 1, height - 1)
      let column1 = min(column0 + 1, width - 1)
      let rowAmount = Float(min(max(rowPosition - Double(row0), 0), 1))
      let columnAmount = Float(min(max(columnPosition - Double(column0), 0), 1))
      let top = values[row0 * width + column0]
        + (values[row0 * width + column1] - values[row0 * width + column0]) * columnAmount
      let bottom = values[row1 * width + column0]
        + (values[row1 * width + column1] - values[row1 * width + column0]) * columnAmount
      return top + (bottom - top) * rowAmount
    }

    func frameSample(
      _ values: [Float],
      latitude: Double,
      longitude: Double,
      normalizePercent: Bool = true
    ) -> Float {
      guard frame.width > 1,
            frame.height > 1,
            values.count == frame.width * frame.height else { return 0 }
      let latitudeDirection = frame.latitudeLast >= frame.latitudeFirst ? 1.0 : -1.0
      let longitudeDirection = frame.longitudeLast >= frame.longitudeFirst ? 1.0 : -1.0
      let rowPosition = (latitude - frame.latitudeFirst)
        / (latitudeDirection * max(frame.latitudeIncrement, 0.000_001))
      let columnPosition = (longitude - frame.longitudeFirst)
        / (longitudeDirection * max(frame.longitudeIncrement, 0.000_001))
      guard rowPosition >= 0,
            rowPosition <= Double(frame.height - 1),
            columnPosition >= 0,
            columnPosition <= Double(frame.width - 1) else { return 0 }
      let value = bilinearSample(
        values,
        width: frame.width,
        height: frame.height,
        rowPosition: rowPosition,
        columnPosition: columnPosition
      )
      return normalizePercent && value > 1.5 ? value / 100 : value
    }

    func observationSample(latitude: Double, longitude: Double) -> Float {
      guard let observation,
            observation.width > 1,
            observation.height > 1,
            observation.cloudTopSignal.count == observation.width * observation.height else {
        return 0
      }
      let rowPosition = (observation.latitudeFirst - latitude)
        / max(observation.latitudeIncrement, 0.000_001)
      let columnPosition = (longitude - observation.longitudeFirst)
        / max(observation.longitudeIncrement, 0.000_001)
      guard rowPosition >= 0,
            rowPosition <= Double(observation.height - 1),
            columnPosition >= 0,
            columnPosition <= Double(observation.width - 1) else { return 0 }
      return bilinearSample(
        observation.cloudTopSignal,
        width: observation.width,
        height: observation.height,
        rowPosition: rowPosition,
        columnPosition: columnPosition
      )
    }

    func nowcastSample(latitude: Double, longitude: Double) -> Float {
      guard let nowcast,
            nowcast.width > 1,
            nowcast.height > 1,
            nowcast.rainSignal.count == nowcast.width * nowcast.height else {
        return 0
      }
      let rowPosition = (nowcast.latitudeFirst - latitude)
        / max(nowcast.latitudeIncrement, 0.000_001)
      let columnPosition = (longitude - nowcast.longitudeFirst)
        / max(nowcast.longitudeIncrement, 0.000_001)
      guard rowPosition >= 0,
            rowPosition <= Double(nowcast.height - 1),
            columnPosition >= 0,
            columnPosition <= Double(nowcast.width - 1) else { return 0 }
      return bilinearSample(
        nowcast.rainSignal,
        width: nowcast.width,
        height: nowcast.height,
        rowPosition: rowPosition,
        columnPosition: columnPosition
      )
    }

    func smoothstep(_ low: Float, _ high: Float, _ value: Float) -> Float {
      let amount = min(max((value - low) / max(high - low, 0.000_001), 0), 1)
      return amount * amount * (3 - 2 * amount)
    }

    // Web-Mercator latitude is nonlinear, but a row shares one latitude and a
    // column shares one longitude. Precomputing both avoids hundreds of
    // thousands of MKMapPoint.coordinate conversions on the UI thread.
    let latitudes = (0..<height).map { row in
      MKMapPoint(
        x: overlayMapRect.midX,
        y: overlayMapRect.minY + Double(row) / Double(height - 1) * overlayMapRect.height
      ).coordinate.latitude
    }
    let longitudes = (0..<width).map { column in
      MKMapPoint(
        x: overlayMapRect.minX + Double(column) / Double(width - 1) * overlayMapRect.width,
        y: overlayMapRect.midY
      ).coordinate.longitude
    }

    for row in 0..<height {
      for column in 0..<width {
        // The MapKit renderer draws in Web-Mercator map points. Sample the
        // weather texture in that same projection so it stays registered with
        // Apple's terrain at oblique pitch and close zoom levels.
        let latitude = latitudes[row]
        let longitude = longitudes[column]
        let index = row * width + column
        let offset = index * 4

        let modelRainMMH = showsPrecipitation
          ? frameSample(
            frame.precipitationMMH,
            latitude: latitude,
            longitude: longitude,
            normalizePercent: false
          )
          : 0
        maximumPrecipitationMMH = max(maximumPrecipitationMMH, modelRainMMH)
        let modelRainSignal = smoothstep(0.08, 18, modelRainMMH)
        let observedRainSignal = usesNowcast ? nowcastSample(
          latitude: latitude,
          longitude: longitude
        ) : 0
        let rainSignal = usesNowcast
          ? modelRainSignal + (observedRainSignal - modelRainSignal) * weight
          : modelRainSignal
        rainField[index] = rainSignal

        if showsPrecipitation, rainSignal > 0.025 {
          // The animated atmosphere layer provides the visible falling rain.
          // Keep only a subdued cool wet footprint on the terrain so the
          // precipitation cannot be mistaken for blue cloud cover.
          let textureAmount = Float(
            0.94 + 0.06 * sin(Double(row) * 0.31 + Double(column) * 0.17)
          )
          let rainAlpha = min(
            max((0.018 + smoothstep(0.02, 0.65, rainSignal) * 0.072)
              * textureAmount, 0),
            0.10
          )
          let rainBlue = min(0.36 + rainSignal * 0.08, 0.46)
          let rainGreen = min(0.30 + rainSignal * 0.07, 0.39)
          let rainRed = min(0.23 + rainSignal * 0.05, 0.30)
          let byteAlpha = UInt8((rainAlpha * 255).rounded())
          let premultiplier = Float(byteAlpha) / 255
          rainPixels[offset] = UInt8((rainRed * premultiplier * 255).rounded())
          rainPixels[offset + 1] = UInt8((rainGreen * premultiplier * 255).rounded())
          rainPixels[offset + 2] = UInt8((rainBlue * premultiplier * 255).rounded())
          rainPixels[offset + 3] = byteAlpha
          hasRainPixels = true
        }

        if showsClouds {
          let modelCloud = frameSample(frame.totalCloud, latitude: latitude, longitude: longitude)
          let observedCloud = observationSample(latitude: latitude, longitude: longitude)
          let blendedCloud = observation == nil
            ? modelCloud
            : modelCloud + (observedCloud - modelCloud) * weight
          // Rain must visually originate below cloud. JMA nowcast and
          // Himawari are independent analyses, so anchor a minimum canopy to
          // active rain while preserving the observed cloud outline elsewhere.
          let cloud = max(blendedCloud, rainSignal * 0.82)
          cloudField[index] = cloud
          if cloud > 0.045 {
            let billow = Float(
              0.50
                + 0.28 * sin(
                  Double(row) * 0.127
                    + Double(column) * 0.083
                    + sin(Double(row) * 0.033) * 2.1
                )
                + 0.22 * sin(Double(row) * 0.049 - Double(column) * 0.151)
            )
            let wisp = 0.18 + smoothstep(0.30, 0.72, billow) * 0.86
            let visibleCloud = pow(smoothstep(0.12, 0.84, cloud), 0.85)
            let cloudAlpha = min(
              max(
                visibleCloud
                  * (0.12 + cloud * 0.16)
                  * wisp,
                0
              ),
              0.30
            )
            let shade = min(max(0.91 + cloud * 0.075, 0), 1)
            let byteAlpha = UInt8((cloudAlpha * 255).rounded())
            let premultiplier = Float(byteAlpha) / 255
            cloudPixels[offset] = UInt8((shade * premultiplier * 255).rounded())
            cloudPixels[offset + 1] = UInt8((min(shade + 0.015, 1) * premultiplier * 255).rounded())
            cloudPixels[offset + 2] = UInt8((min(shade + 0.025, 1) * premultiplier * 255).rounded())
            cloudPixels[offset + 3] = byteAlpha
            hasCloudPixels = true
          }
        }
      }
    }

    func makeImage(pixels: [UInt8], hasContent: Bool) -> CGImage? {
      guard hasContent,
            let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
      return CGImage(
        width: width,
        height: height,
        bitsPerComponent: 8,
        bitsPerPixel: 32,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGBitmapInfo(
          rawValue: CGImageAlphaInfo.premultipliedLast.rawValue
            | CGBitmapInfo.byteOrder32Big.rawValue
        ),
        provider: provider,
        decode: nil,
        shouldInterpolate: true,
        intent: .defaultIntent
      )
    }

    let cloudImage = makeImage(pixels: cloudPixels, hasContent: hasCloudPixels)
    let rainImage = makeImage(pixels: rainPixels, hasContent: hasRainPixels)
    guard cloudImage != nil || rainImage != nil else { return nil }

    // Retain the same georeferenced field used by the tile overlay. The map
    // coordinator later selects a fixed number of representative cells from
    // only the visible area. This gives close views enough satellite cloud
    // detail without making regional views (or every camera move) process an
    // unbounded list of puffs.
    let atmosphereField = Regional3DAppleAtmosphereField(
      width: width,
      height: height,
      mapRect: overlayMapRect,
      cloudSignal: cloudField.map {
        UInt8((min(max($0, 0), 1) * 255).rounded())
      },
      rainSignal: rainField.map {
        UInt8((min(max($0, 0), 1) * 255).rounded())
      }
    )

    var sourceParts: [String] = []
    if showsClouds {
      sourceParts.append(weight > 0.05 && observation != nil ? "ひまわりIR実況" : "モデル雲量")
    }
    if showsPrecipitation {
      sourceParts.append(usesNowcast ? "雲下の気象庁降水実況" : "雲下のモデル降水予報")
    }
    let sources = sourceParts.isEmpty
      ? "気象レイヤー未選択"
      : sourceParts.joined(separator: " + ")
    let validTime: Date
    if usesNowcast {
      validTime = nowcast?.validTime ?? frame.validTime
    } else if showsClouds, weight > 0.05, let observation {
      validTime = observation.validTime
    } else {
      validTime = frame.validTime
    }
    let synopticImage = Regional3DSynopticOverlayRenderer.transparentOverlay(
      frame: frame,
      overlay: synopticOverlay,
      jmaSurfaceChart: jmaSurfaceChart?.image,
      size: CGSize(width: width, height: height)
    )?.cgImage
    return Regional3DAppleWeatherPayload(
      cloudImage: cloudImage,
      rainImage: rainImage,
      atmosphereField: atmosphereField,
      mapRect: overlayMapRect,
      sourceText: sources,
      validTime: validTime,
      maximumPrecipitationMMH: maximumPrecipitationMMH,
      observationValidTime: showsClouds ? observation?.validTime : nil,
      precipitationValidTime: showsPrecipitation
        ? (usesNowcast ? nowcast?.validTime : frame.validTime)
        : nil,
      modelValidTime: frame.validTime,
      nowcastFrame: usesNowcast ? nowcast?.sourceFrame : nil,
      nowcastAlpha: usesNowcast ? CGFloat(weight) : 0,
      hasCloudLayer: cloudImage != nil,
      hasRainLayer: rainImage != nil,
      frame: frame,
      jmaSurfaceChart: jmaSurfaceChart,
      initialSynopticOverlay: synopticOverlay,
      initialSynopticImage: synopticImage
    )
  }
}

private enum Regional3DAppleMapPhase: Equatable {
  case loading
  case partial
  case ready
  case failed(String)
}

/// Apple Maps owns labels and 3D geometry in this mode. Unlike the RealityKit
/// weather surface, place names are not baked into a texture and therefore do
/// not stretch when the camera pitches or approaches the terrain.
struct Regional3DAppleMapView: View {
  @Environment(\.dismiss) private var dismiss
  let target: Regional3DAppleMapTarget
  let weather: Regional3DAppleWeatherPayload?
  let onHighAltitudeHandoff: (Regional3DHybridCameraHandoff) -> Void

  @State private var resetToken = 0
  @State private var requestedPitch: CGFloat
  @State private var cameraMode: Regional3DCameraMode
  @State private var pitchCommand = 0
  @State private var mapPhase: Regional3DAppleMapPhase = .loading
  @State private var showsReadyToast = false
  @State private var showsControls = false
  @State private var showsTerrain3D: Bool
  @State private var showsCloudLayer: Bool
  @State private var showsRainLayer: Bool
  @State private var showsDiagnosticRadar = false
  @State private var selectedSynopticOverlay: Regional3DSynopticOverlay
  @State private var showsSynopticOverlay: Bool
  @State private var synopticImage: CGImage?
  @State private var isPreparingHighAltitude3D = false
  @State private var highAltitudeTransitionProgress: CGFloat = 0
  @State private var projectedAtmosphere: [Regional3DAppleProjectedAtmosphereCell] = []
  @State private var currentCameraHandoff: Regional3DHybridCameraHandoff

  private static let validTimeFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
    formatter.dateFormat = "MM/dd HH:mm"
    return formatter
  }()

  init(
    target: Regional3DAppleMapTarget,
    weather: Regional3DAppleWeatherPayload?,
    onHighAltitudeHandoff: @escaping (Regional3DHybridCameraHandoff) -> Void
  ) {
    self.target = target
    self.weather = weather
    self.onHighAltitudeHandoff = onHighAltitudeHandoff
    let initialMode = Self.cameraMode(for: target.pitch)
    _cameraMode = State(initialValue: initialMode)
    _requestedPitch = State(initialValue: Self.pitch(for: initialMode))
    _showsTerrain3D = State(initialValue: true)
    // SwiftUI may construct the full-screen destination once with `weather`
    // still nil, then inject the payload in the next transaction. Persisting
    // that transient nil as an OFF state kept both layers disabled even though
    // the banner and payload had subsequently become valid. Default the user's
    // visibility choice to ON; missing images remain a harmless no-op and keep
    // their corresponding controls disabled.
    _showsCloudLayer = State(initialValue: true)
    _showsRainLayer = State(initialValue: true)
    let initialSynopticOverlay = weather?.initialSynopticOverlay ?? .none
    let initialSynopticImage = weather?.initialSynopticImage
    _selectedSynopticOverlay = State(initialValue: initialSynopticOverlay)
    _showsSynopticOverlay = State(
      initialValue: initialSynopticOverlay != .none && initialSynopticImage != nil
    )
    _synopticImage = State(initialValue: initialSynopticImage)
    _currentCameraHandoff = State(initialValue: Regional3DHybridCameraHandoff(
      coordinate: target.coordinate,
      distance: target.distance,
      pitch: target.pitch,
      heading: target.heading
    ))
  }

  var body: some View {
    ZStack {
      Regional3DAppleMapRepresentable(
        target: target,
        weather: weather,
        resetToken: resetToken,
        requestedPitch: requestedPitch,
        pitchCommand: pitchCommand,
        showsTerrain3D: showsTerrain3D,
        showsCloudLayer: showsCloudLayer,
        showsRainLayer: showsRainLayer,
        showsDiagnosticRadar: showsDiagnosticRadar,
        synopticOverlay: selectedSynopticOverlay,
        synopticImage: synopticImage,
        showsSynopticOverlay: showsSynopticOverlay,
        onHighAltitudeHandoff: prepareHighAltitude3D,
        currentCameraHandoff: $currentCameraHandoff,
        projectedAtmosphere: $projectedAtmosphere,
        phase: $mapPhase
      )
        .ignoresSafeArea()

      Regional3DAppleAtmosphereOverlay(
        cells: projectedAtmosphere,
        showsClouds: showsCloudLayer,
        showsRain: showsRainLayer
      )
      .ignoresSafeArea()
      .allowsHitTesting(false)

      if mapPhase == .loading {
        VStack(spacing: 10) {
          ProgressView()
          Text("Apple 3D地図へ切替中")
            .font(.subheadline.weight(.semibold))
          Text("衛星画像・地名・立体地形が揃うまでお待ちください")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .allowsHitTesting(false)
      }

      if case .failed(let message) = mapPhase {
        VStack(spacing: 12) {
          Image(systemName: "exclamationmark.triangle.fill")
            .font(.title2)
            .foregroundStyle(.yellow)
          Text("Apple 3D地図を読み込めませんでした")
            .font(.subheadline.weight(.semibold))
          Text(message)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
          HStack(spacing: 10) {
            Button("元の3Dへ戻る") { dismiss() }
              .buttonStyle(.bordered)
            Button("再試行") {
              mapPhase = .loading
              resetToken += 1
            }
            .buttonStyle(.borderedProminent)
          }
        }
        .padding(18)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
        .padding(.horizontal, 28)
      }

      if showsReadyToast {
        VStack {
          Spacer()
          Label(readyToastText, systemImage: readyToastIcon)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 11)
            .background(.ultraThinMaterial, in: Capsule())
            .padding(.bottom, showsControls ? 524 : 28)
        }
        .transition(.move(edge: .bottom).combined(with: .opacity))
        .allowsHitTesting(false)
      }

      if isPreparingHighAltitude3D {
        Regional3DHighAltitudeTransitionView(
          weather: weather,
          progress: highAltitudeTransitionProgress
        )
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .zIndex(60)
      }

      VStack(spacing: 10) {
        HStack(spacing: 10) {
          Button {
            dismiss()
          } label: {
            Image(systemName: "xmark")
              .font(.headline.weight(.bold))
              .frame(width: 46, height: 46)
          }
          .buttonStyle(.borderedProminent)
          .buttonBorderShape(.circle)
          .tint(.black.opacity(0.68))
          .accessibilityLabel("Apple 3D地図を閉じる")

          VStack(alignment: .leading, spacing: 2) {
            Text("Apple 3D 地図")
              .font(.headline)
            Text(target.title)
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
          }
          .padding(.horizontal, 14)
          .padding(.vertical, 9)
          .background(.ultraThinMaterial, in: Capsule())

          Spacer()

          Button {
            withAnimation(.easeInOut(duration: 0.2)) {
              showsControls.toggle()
            }
          } label: {
            Label("操作", systemImage: "slider.horizontal.3")
              .font(.caption.weight(.semibold))
              .frame(minWidth: 58, minHeight: 32)
          }
          .buttonStyle(Regional3DAppleControlButtonStyle())
          .accessibilityLabel("Apple 3D地図の詳細操作を表示")
        }

        appleTimeDomainBanner

        Spacer()
      }
      .padding(.horizontal, 14)
      .padding(.top, 8)

      if showsControls {
        VStack {
          Spacer()
          appleControlsSheet
            .padding(.horizontal, 12)
            .padding(.bottom, 12)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }
        .zIndex(30)
      }
    }
    .task(id: mapPhase) {
      guard mapPhase == .ready || mapPhase == .partial else {
        showsReadyToast = false
        return
      }
      withAnimation(.easeOut(duration: 0.2)) {
        showsReadyToast = true
      }
      try? await Task.sleep(for: .seconds(3))
      guard !Task.isCancelled else { return }
      withAnimation(.easeIn(duration: 0.2)) {
        showsReadyToast = false
      }
    }
    .task(id: selectedSynopticOverlay) {
      refreshSynopticOverlay()
    }
  }

  private var readyToastText: String {
    mapPhase == .ready
      ? "Apple 3D地図に切り替えました"
      : "Apple 3Dへ切替済み・高精細タイルを読込中"
  }

  private var readyToastIcon: String {
    mapPhase == .ready ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath"
  }

  private var appleTimeDomainBanner: some View {
    HStack(spacing: 8) {
      Capsule()
        .fill(.cyan)
        .frame(width: 38, height: 6)
      Text("Apple 3D")
        .fontWeight(.semibold)
      if let weather {
        Text(weather.sourceText)
          .foregroundStyle(.cyan)
          .lineLimit(1)
        Spacer(minLength: 4)
        Text(Self.validTimeFormatter.string(from: weather.validTime))
          .monospacedDigit()
      } else {
        Text("気象レイヤーなし")
          .foregroundStyle(.secondary)
        Spacer()
      }
    }
    .font(.caption)
    .padding(.horizontal, 12)
    .padding(.vertical, 9)
    .background(.black.opacity(0.72), in: Capsule())
    .foregroundStyle(.white)
  }

  private var appleControlsSheet: some View {
    VStack(spacing: 0) {
      HStack {
        Label("3D操作", systemImage: "slider.horizontal.3")
          .font(.headline)
        Spacer()
        Button {
          withAnimation(.easeInOut(duration: 0.2)) {
            showsControls = false
          }
        } label: {
          Label("閉じる", systemImage: "xmark.circle.fill")
            .labelStyle(.titleAndIcon)
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Apple 3D操作を閉じる")
      }
      .padding(.horizontal, 16)

      ScrollView {
        VStack(spacing: 14) {
          GroupBox("視点") {
            VStack(spacing: 12) {
              Picker(
                "視点モード",
                selection: Binding(
                  get: { cameraMode },
                  set: { selectCameraMode($0) }
                )
              ) {
                Label("俯瞰", systemImage: "map").tag(Regional3DCameraMode.overview)
                Label("遊覧", systemImage: "airplane").tag(Regional3DCameraMode.flight)
                Label("雲中", systemImage: "cloud.fog").tag(Regional3DCameraMode.cloud)
              }
              .pickerStyle(.segmented)

              HStack(spacing: 10) {
                Button {
                  resetCamera()
                } label: {
                  Image(systemName: "viewfinder")
                    .frame(width: 32, height: 32)
                }
                .buttonStyle(Regional3DAppleControlButtonStyle())
                .accessibilityLabel("Apple 3D地図の視点を戻す")

                Button {
                  let handoff = Regional3DHybridCameraHandoff(
                    coordinate: currentCameraHandoff.coordinate,
                    distance: max(currentCameraHandoff.distance, 650_000),
                    pitch: currentCameraHandoff.pitch,
                    heading: currentCameraHandoff.heading
                  )
                  prepareHighAltitude3D(handoff)
                } label: {
                  Label("高高度3Dへ", systemImage: "globe.asia.australia.fill")
                    .frame(minHeight: 32)
                }
                .buttonStyle(Regional3DAppleControlButtonStyle())
                .accessibilityLabel("現在地点と方角を保って高高度3Dへ移行")
                Spacer()
              }
            }
            .padding(.top, 6)
          }

          GroupBox("立体表示・気象レイヤー") {
            VStack(alignment: .leading, spacing: 10) {
              Toggle(isOn: $showsTerrain3D) {
                Label("立体地形", systemImage: "building.2.crop.circle")
              }

              Toggle(isOn: $showsCloudLayer) {
                Label("雲（ひまわりIR・モデル）", systemImage: "cloud.fill")
              }
              .disabled(weather?.hasCloudLayer != true)

              Toggle(isOn: $showsRainLayer) {
                Label("雲下の降雨表現", systemImage: "cloud.rain.fill")
              }
              .disabled(weather?.hasRainLayer != true)

              Toggle(isOn: $showsDiagnosticRadar) {
                Label("気象庁色階級（診断用）", systemImage: "square.3.layers.3d.down.right")
              }
              .disabled(weather?.nowcastFrame == nil)

              Label(
                "ひまわり基準の白い雲を地図へ位置合わせし、降水域では雲底から地表まで雨脚を表示します",
                systemImage: "info.circle"
              )
              .font(.caption2)
              .foregroundStyle(.secondary)

              Divider()

              Menu {
                ForEach(Regional3DSynopticOverlay.allCases) { overlay in
                  Button {
                    selectSynopticOverlay(overlay)
                  } label: {
                    Label(overlay.title, systemImage: overlay.systemImage)
                  }
                  .disabled(!isSynopticOverlayAvailable(overlay))
                }
              } label: {
                HStack {
                  Label(
                    selectedSynopticOverlay.title,
                    systemImage: selectedSynopticOverlay.systemImage
                  )
                  Spacer()
                  Image(systemName: "chevron.up.chevron.down")
                    .font(.caption2.weight(.bold))
                }
                .frame(minHeight: 32)
              }
              .buttonStyle(.bordered)

              if selectedSynopticOverlay != .none {
                Toggle("天気図を表示", isOn: $showsSynopticOverlay)
                  .disabled(synopticImage == nil)
              }

              if let weather {
                VStack(alignment: .leading, spacing: 5) {
                  if weather.hasRainLayer {
                    Label("白い雲の下に落下する雨脚を表示", systemImage: "checkmark.seal")
                      .foregroundStyle(.cyan)
                  }
                  if showsDiagnosticRadar {
                    Label("色階級は形状確認用のみ", systemImage: "stethoscope")
                      .foregroundStyle(.orange)
                  }
                  if let observationValidTime = weather.observationValidTime {
                    weatherTimeRow("ひまわり", date: observationValidTime)
                  }
                  if let precipitationValidTime = weather.precipitationValidTime {
                    weatherTimeRow(
                      weather.nowcastFrame == nil ? "降水予報" : "降水実況",
                      date: precipitationValidTime
                    )
                  }
                  weatherTimeRow("モデル", date: weather.modelValidTime)
                  if weather.maximumPrecipitationMMH > 0.08 {
                    Text(String(format: "モデル降水 最大 %.1f mm/h", weather.maximumPrecipitationMMH))
                      .foregroundStyle(.secondary)
                  }
                }
              }
            }
            .font(.caption.weight(.medium))
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 6)
          }

          Text("1本指: 移動  •  2本指: 角度  •  ひねる: 回転  •  ピンチ: ズーム\n広域へ引くとMapKitが角度を自動的に浅くする場合があります")
            .font(.caption)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding()
      }
    }
    .frame(maxWidth: 460, maxHeight: 500)
    .padding(.top, 4)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    .overlay {
      RoundedRectangle(cornerRadius: 18, style: .continuous)
        .stroke(.white.opacity(0.16), lineWidth: 1)
    }
    .shadow(color: .black.opacity(0.42), radius: 20, y: 10)
  }

  private func resetCamera() {
    mapPhase = .loading
    cameraMode = Self.cameraMode(for: target.pitch)
    requestedPitch = Self.pitch(for: cameraMode)
    pitchCommand += 1
    resetToken += 1
  }

  private func prepareHighAltitude3D(_ handoff: Regional3DHybridCameraHandoff) {
    guard !isPreparingHighAltitude3D else { return }
    isPreparingHighAltitude3D = true
    showsControls = false
    showsReadyToast = false
    highAltitudeTransitionProgress = 0
    // Prepare the still-mounted RealityKit renderer underneath the cover
    // before fading Apple Maps away. The final no-animation dismissal then
    // reveals an already matching camera instead of starting a second move.
    onHighAltitudeHandoff(handoff)
    Task { @MainActor in
      await Task.yield()
      withAnimation(.easeInOut(duration: 1.05)) {
        highAltitudeTransitionProgress = 1
      }
      try? await Task.sleep(for: .milliseconds(1_080))
      guard !Task.isCancelled else { return }
      var transaction = Transaction()
      transaction.disablesAnimations = true
      withTransaction(transaction) {
        dismiss()
      }
    }
  }

  private func selectCameraMode(_ mode: Regional3DCameraMode) {
    cameraMode = mode
    requestedPitch = Self.pitch(for: mode)
    pitchCommand += 1
  }

  private static func cameraMode(for pitch: CGFloat) -> Regional3DCameraMode {
    if pitch >= 72 { return .cloud }
    if pitch >= 24 { return .flight }
    return .overview
  }

  private static func pitch(for mode: Regional3DCameraMode) -> CGFloat {
    switch mode {
    case .overview: 0
    case .flight: 62
    case .cloud: 76
    }
  }

  private func selectSynopticOverlay(_ overlay: Regional3DSynopticOverlay) {
    showsSynopticOverlay = false
    synopticImage = nil
    selectedSynopticOverlay = overlay
  }

  private func isSynopticOverlayAvailable(_ overlay: Regional3DSynopticOverlay) -> Bool {
    if overlay == .none { return true }
    guard let weather else { return false }
    if overlay == .jmaSurface {
      return weather.jmaSurfaceChart?.image != nil
    }
    return overlay.isAvailable(in: weather.frame)
  }

  @MainActor
  private func refreshSynopticOverlay() {
    guard selectedSynopticOverlay != .none,
          let weather,
          isSynopticOverlayAvailable(selectedSynopticOverlay) else {
      synopticImage = nil
      showsSynopticOverlay = false
      return
    }
    let nextImage = Regional3DSynopticOverlayRenderer.transparentOverlay(
      frame: weather.frame,
      overlay: selectedSynopticOverlay,
      jmaSurfaceChart: weather.jmaSurfaceChart?.image,
      size: CGSize(
        width: weather.cloudImage?.width ?? weather.rainImage?.width ?? 562,
        height: weather.cloudImage?.height ?? weather.rainImage?.height ?? 442
      )
    )?.cgImage
    synopticImage = nextImage
    showsSynopticOverlay = nextImage != nil
  }

  private func weatherTimeRow(_ label: String, date: Date) -> some View {
    HStack(spacing: 8) {
      Text(label)
        .foregroundStyle(.secondary)
      Spacer(minLength: 8)
      Text(Self.validTimeFormatter.string(from: date))
        .monospacedDigit()
    }
  }
}

private struct Regional3DAppleAtmosphereOverlay: UIViewRepresentable {
  let cells: [Regional3DAppleProjectedAtmosphereCell]
  let showsClouds: Bool
  let showsRain: Bool

  func makeUIView(context: Context) -> Regional3DAppleAtmosphereUIView {
    Regional3DAppleAtmosphereUIView(frame: .zero)
  }

  func updateUIView(_ view: Regional3DAppleAtmosphereUIView, context: Context) {
    view.update(cells: cells, showsClouds: showsClouds, showsRain: showsRain)
  }

  static func dismantleUIView(
    _ view: Regional3DAppleAtmosphereUIView,
    coordinator: Void
  ) {
    view.invalidate()
  }
}

private final class Regional3DAppleAtmosphereUIView: UIView {
  private var cells: [Regional3DAppleProjectedAtmosphereCell] = []
  private var showsClouds = true
  private var showsRain = true
  private var displayLink: CADisplayLink?
  private var cloudSpriteCache: [Int: UIImage] = [:]

  override init(frame: CGRect) {
    super.init(frame: frame)
    isOpaque = false
    backgroundColor = .clear
    isUserInteractionEnabled = false
    let link = CADisplayLink(target: self, selector: #selector(advanceAtmosphere))
    link.preferredFrameRateRange = CAFrameRateRange(
      minimum: 8,
      maximum: 15,
      preferred: 12
    )
    link.add(to: .main, forMode: .common)
    displayLink = link
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func update(
    cells: [Regional3DAppleProjectedAtmosphereCell],
    showsClouds: Bool,
    showsRain: Bool
  ) {
    self.cells = cells
    self.showsClouds = showsClouds
    self.showsRain = showsRain
    displayLink?.isPaused = !showsRain || cells.isEmpty
    setNeedsDisplay()
  }

  func invalidate() {
    displayLink?.invalidate()
    displayLink = nil
  }

  @objc private func advanceAtmosphere() {
    setNeedsDisplay()
  }

  override func draw(_ rect: CGRect) {
    guard let context = UIGraphicsGetCurrentContext(), !cells.isEmpty else { return }
    let timestamp = CACurrentMediaTime()

    if showsClouds {
      // A soft screen-space ground shadow is deliberately separate from the
      // white satellite tile. It makes the elevated canopy read as part of
      // Apple's terrain while remaining cheap enough to redraw with rain.
      context.saveGState()
      for cell in cells {
        let intensity = CGFloat(min(max(cell.cloudSignal, 0), 1))
        guard intensity > 0.055, cell.depthAmount > 0.015 else { continue }
        let radius = cell.radius
        cloudShadowSprite().draw(
          in: CGRect(
            x: cell.groundPoint.x - radius * 1.90 + radius * 0.24,
            y: cell.groundPoint.y - radius * 0.30 + radius * 0.12,
            width: radius * 3.80,
            height: radius * 0.72
          ),
          blendMode: .multiply,
          alpha: min(0.055 + intensity * 0.095, 0.14) * cell.depthAmount
        )
      }
      context.restoreGState()
    }

    if showsRain {
      context.saveGState()
      context.setLineCap(.round)
      let rainCurtainGradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
          UIColor(red: 0.44, green: 0.49, blue: 0.52, alpha: 0.012).cgColor,
          UIColor(red: 0.36, green: 0.43, blue: 0.47, alpha: 0.11).cgColor,
          UIColor(red: 0.46, green: 0.51, blue: 0.54, alpha: 0.012).cgColor
        ] as CFArray,
        locations: [0, 0.58, 1]
      )
      for cell in cells {
        let intensity = CGFloat(min(max(cell.rainSignal, 0), 1))
        guard intensity > 0.02 else { continue }
        let cloudBaseY = cell.cloudPoint.y + cell.radius * 0.16
        let fallDistance = max(cell.groundPoint.y - cloudBaseY, 14)

        if let rainCurtainGradient, fallDistance > 16 {
          context.saveGState()
          let topHalfWidth = cell.radius * (0.92 + intensity * 0.34)
          let bottomHalfWidth = cell.radius * (0.32 + intensity * 0.24)
          let curtain = CGMutablePath()
          curtain.move(to: CGPoint(x: cell.cloudPoint.x - topHalfWidth, y: cloudBaseY))
          curtain.addLine(to: CGPoint(x: cell.cloudPoint.x + topHalfWidth, y: cloudBaseY))
          curtain.addLine(to: CGPoint(x: cell.groundPoint.x + bottomHalfWidth, y: cell.groundPoint.y))
          curtain.addLine(to: CGPoint(x: cell.groundPoint.x - bottomHalfWidth, y: cell.groundPoint.y))
          curtain.closeSubpath()
          context.addPath(curtain)
          context.clip()
          context.setAlpha(
            min(0.24 + intensity * 0.27, 0.48)
              * (0.42 + cell.depthAmount * 0.58)
          )
          context.drawLinearGradient(
            rainCurtainGradient,
            start: CGPoint(x: cell.cloudPoint.x, y: cloudBaseY),
            end: cell.groundPoint,
            options: []
          )
          context.restoreGState()
        }

        let dropCount = 2 + Int((intensity * 8).rounded(.down))
        let speed = 0.72 + Double(intensity) * 1.25
        context.setLineWidth(max(0.52, cell.radius * 0.022))
        context.setStrokeColor(
          UIColor(
            red: 0.42,
            green: 0.49,
            blue: 0.52,
            alpha: min(0.15 + intensity * 0.29, 0.42)
              * (0.45 + cell.depthAmount * 0.55)
          ).cgColor
        )
        for drop in 0..<dropCount {
          let offset = Double(cell.seed) + Double(drop) / Double(dropCount)
          let phase = (timestamp * speed + offset).truncatingRemainder(dividingBy: 1)
          let startY = cloudBaseY + CGFloat(phase) * fallDistance
          guard startY < cell.groundPoint.y else { continue }
          let sway = sin(
            timestamp * 1.7 + Double(cell.seed) * 11 + Double(drop) * 2.1
          )
          let x = cell.cloudPoint.x + CGFloat(sway) * cell.radius * 0.72
          let length = min(7 + intensity * 15, cell.groundPoint.y - startY)
          context.move(to: CGPoint(x: x, y: startY))
          context.addLine(to: CGPoint(x: x + length * 0.10, y: startY + length))
          context.strokePath()
        }
      }
      context.restoreGState()
    }

    if showsClouds {
      context.saveGState()
      for cell in cells {
        let intensity = CGFloat(min(max(cell.cloudSignal, 0), 1))
        guard intensity > 0.04, cell.depthAmount > 0.015 else { continue }
        let radius = cell.radius
        let widthVariation = 1.82 + CGFloat(cell.seed) * 0.74
        let heightVariation = 0.74 + CGFloat(
          sin(Double(cell.seed) * 19.0)
        ) * 0.10
        let sprite = cloudSprite(seed: cell.seed, intensity: intensity)
        let spriteRect = CGRect(
          x: cell.cloudPoint.x - radius * widthVariation,
          y: cell.cloudPoint.y - radius * heightVariation,
          width: radius * widthVariation * 2,
          height: radius * (1.42 + CGFloat(cell.seed) * 0.32)
        )
        sprite.draw(
          in: spriteRect,
          blendMode: .normal,
          alpha: min(0.30 + intensity * 0.34, 0.63) * cell.depthAmount
        )
      }
      context.restoreGState()
    }
  }

  private func cloudSprite(seed: Float, intensity: CGFloat) -> UIImage {
    let seedBucket = max(0, min(Int((seed * 4_096).rounded()), 4_095)) % 32
    let densityBucket = max(0, min(Int((intensity * 4).rounded()), 4))
    let cacheKey = densityBucket * 32 + seedBucket
    if let cached = cloudSpriteCache[cacheKey] {
      return cached
    }

    let format = UIGraphicsImageRendererFormat()
    format.opaque = false
    format.scale = 1
    let renderer = UIGraphicsImageRenderer(
      size: CGSize(width: 144, height: 82),
      format: format
    )
    var randomState = UInt64(cacheKey + 1) &* 7_919 + 104_729
    func nextRandom() -> CGFloat {
      randomState = randomState &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return CGFloat((randomState >> 40) & 0xFF_FFFF) / CGFloat(0xFF_FFFF)
    }

    let image = renderer.image { rendererContext in
      let spriteContext = rendererContext.cgContext

      for index in 0..<6 {
        let fraction = (CGFloat(index) + nextRandom() * 1.15) / 6
        let center = CGPoint(
          x: 14 + fraction * 116,
          y: 56 + (nextRandom() - 0.5) * 12
        )
        let radius = 16 + nextRandom() * 14
        guard let gradient = CGGradient(
          colorsSpace: CGColorSpaceCreateDeviceRGB(),
          colors: [
            UIColor(red: 0.36, green: 0.41, blue: 0.47, alpha: 0.52).cgColor,
            UIColor(red: 0.60, green: 0.65, blue: 0.70, alpha: 0.20).cgColor,
            UIColor(white: 0.78, alpha: 0).cgColor
          ] as CFArray,
          locations: [0, 0.54, 1]
        ) else { continue }
        spriteContext.drawRadialGradient(
          gradient,
          startCenter: center,
          startRadius: 0,
          endCenter: center,
          endRadius: radius,
          options: []
        )
      }

      let puffCount = 8 + densityBucket
      for index in 0..<puffCount {
        let fraction = (CGFloat(index) + nextRandom() * 1.35) / CGFloat(puffCount)
        let arch = sin(fraction * .pi)
        let center = CGPoint(
          x: 10 + fraction * 124,
          y: 52 - arch * (17 + nextRandom() * 12) + (nextRandom() - 0.5) * 13
        )
        let radius = 11 + nextRandom() * 15 + arch * 6
        guard let gradient = CGGradient(
          colorsSpace: CGColorSpaceCreateDeviceRGB(),
          colors: [
            UIColor(red: 1.00, green: 0.99, blue: 0.95, alpha: 0.94).cgColor,
            UIColor(red: 0.94, green: 0.96, blue: 0.97, alpha: 0.48).cgColor,
            UIColor(red: 0.82, green: 0.86, blue: 0.90, alpha: 0).cgColor
          ] as CFArray,
          locations: [0, 0.48, 1]
        ) else { continue }
        spriteContext.drawRadialGradient(
          gradient,
          startCenter: CGPoint(x: center.x - radius * 0.14, y: center.y - radius * 0.18),
          startRadius: 0,
          endCenter: center,
          endRadius: radius,
          options: []
        )
      }
    }
    cloudSpriteCache[cacheKey] = image
    return image
  }

  private func cloudShadowSprite() -> UIImage {
    let cacheKey = -1
    if let cached = cloudSpriteCache[cacheKey] {
      return cached
    }
    let format = UIGraphicsImageRendererFormat()
    format.opaque = false
    format.scale = 1
    let image = UIGraphicsImageRenderer(
      size: CGSize(width: 160, height: 48),
      format: format
    ).image { rendererContext in
      guard let gradient = CGGradient(
        colorsSpace: CGColorSpaceCreateDeviceRGB(),
        colors: [
          UIColor(red: 0.05, green: 0.09, blue: 0.13, alpha: 0.72).cgColor,
          UIColor(red: 0.08, green: 0.12, blue: 0.16, alpha: 0.24).cgColor,
          UIColor.clear.cgColor
        ] as CFArray,
        locations: [0, 0.48, 1]
      ) else { return }
      rendererContext.cgContext.drawRadialGradient(
        gradient,
        startCenter: CGPoint(x: 80, y: 24),
        startRadius: 0,
        endCenter: CGPoint(x: 80, y: 24),
        endRadius: 80,
        options: []
      )
    }
    cloudSpriteCache[cacheKey] = image
    return image
  }
}

struct Regional3DHighAltitudeTransitionView: View {
  let weather: Regional3DAppleWeatherPayload?
  let progress: CGFloat

  var body: some View {
    GeometryReader { geometry in
      let mapWidth = geometry.size.width * 0.92
      let mapHeight = mapWidth / CGFloat(Regional3DMapDomain.aspectRatio)
      let reveal = min(max((progress - 0.08) / 0.76, 0), 1)
      let cloudVeil = CGFloat(sin(Double(min(max(progress, 0), 1)) * .pi))

      ZStack {
        Color(red: 0.025, green: 0.040, blue: 0.060)
          .opacity(progress)
          .ignoresSafeArea()

        ZStack {
          Image("Regional3DPublicBaseMap")
            .resizable()
            .interpolation(.high)
            .aspectRatio(contentMode: .fill)

          if let cloudImage = weather?.cloudImage {
            Image(decorative: cloudImage, scale: 1, orientation: .up)
              .resizable()
              .interpolation(.high)
              .aspectRatio(contentMode: .fill)
              .opacity(0.72)
          }

          if let rainImage = weather?.rainImage {
            Image(decorative: rainImage, scale: 1, orientation: .up)
              .resizable()
              .interpolation(.high)
              .aspectRatio(contentMode: .fill)
              .opacity(0.42)
          }
        }
        .frame(width: mapWidth, height: mapHeight)
        .clipped()
        .rotation3DEffect(
          .degrees(10 + Double(reveal) * 48),
          axis: (x: 1, y: 0, z: 0),
          anchor: .center,
          perspective: 0.54
        )
        .scaleEffect(1.10 - reveal * 0.10)
        .offset(y: geometry.size.height * (0.02 + reveal * 0.02))
        .shadow(color: .black.opacity(0.55 * reveal), radius: 22, y: 16)
        .opacity(reveal)

        ZStack {
          Capsule()
            .fill(.white.opacity(0.42))
            .frame(width: geometry.size.width * 1.12, height: 105)
            .offset(
              x: geometry.size.width * (-0.46 + reveal * 0.84),
              y: geometry.size.height * 0.03
            )
          Capsule()
            .fill(Color(red: 0.77, green: 0.86, blue: 0.91).opacity(0.32))
            .frame(width: geometry.size.width * 0.92, height: 138)
            .offset(
              x: geometry.size.width * (0.42 - reveal * 0.70),
              y: geometry.size.height * 0.12
            )
          Ellipse()
            .fill(.white.opacity(0.30))
            .frame(width: geometry.size.width * 0.86, height: 120)
            .offset(y: -geometry.size.height * 0.08)
        }
        .blur(radius: 30)
        .opacity(cloudVeil)
        .blendMode(.screen)
        .allowsHitTesting(false)

        VStack(spacing: 7) {
          Label("高高度3Dへ連続移行", systemImage: "globe.asia.australia.fill")
            .font(.subheadline.weight(.semibold))
          Text("地点・方角・気象時刻を維持")
            .font(.caption2)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 11)
        .background(.ultraThinMaterial, in: Capsule())
        .offset(y: -geometry.size.height * 0.33)
        .opacity(min(reveal * 1.35, 1))
      }
    }
  }
}

private struct Regional3DAppleControlButtonStyle: ButtonStyle {
  func makeBody(configuration: Configuration) -> some View {
    configuration.label
      .padding(.horizontal, 9)
      .padding(.vertical, 7)
      .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 7))
      .opacity(configuration.isPressed ? 0.72 : 1)
  }
}

private struct Regional3DAppleMapRepresentable: UIViewRepresentable {
  let target: Regional3DAppleMapTarget
  let weather: Regional3DAppleWeatherPayload?
  let resetToken: Int
  let requestedPitch: CGFloat
  let pitchCommand: Int
  let showsTerrain3D: Bool
  let showsCloudLayer: Bool
  let showsRainLayer: Bool
  let showsDiagnosticRadar: Bool
  let synopticOverlay: Regional3DSynopticOverlay
  let synopticImage: CGImage?
  let showsSynopticOverlay: Bool
  let onHighAltitudeHandoff: (Regional3DHybridCameraHandoff) -> Void
  @Binding var currentCameraHandoff: Regional3DHybridCameraHandoff
  @Binding var projectedAtmosphere: [Regional3DAppleProjectedAtmosphereCell]
  @Binding var phase: Regional3DAppleMapPhase

  fileprivate struct OverlayConfiguration: Equatable {
    let weatherID: UUID?
    let showsCloudLayer: Bool
    let showsRainLayer: Bool
    let showsDiagnosticRadar: Bool
    let synopticOverlay: Regional3DSynopticOverlay
    let synopticImageID: ObjectIdentifier?
    let showsSynopticOverlay: Bool
  }

  private var overlayConfiguration: OverlayConfiguration {
    OverlayConfiguration(
      weatherID: weather?.id,
      showsCloudLayer: showsCloudLayer,
      showsRainLayer: showsRainLayer,
      showsDiagnosticRadar: showsDiagnosticRadar,
      synopticOverlay: synopticOverlay,
      synopticImageID: synopticImage.map(ObjectIdentifier.init),
      showsSynopticOverlay: showsSynopticOverlay
    )
  }

  func makeCoordinator() -> Coordinator {
    Coordinator(
      phase: $phase,
      currentCameraHandoff: $currentCameraHandoff,
      projectedAtmosphere: $projectedAtmosphere,
      onHighAltitudeHandoff: onHighAltitudeHandoff
    )
  }

  func makeUIView(context: Context) -> MKMapView {
    let mapView = MKMapView(frame: .zero)
    mapView.delegate = context.coordinator
    configureMapAppearance(on: mapView)
    mapView.pointOfInterestFilter = .includingAll
    mapView.isPitchEnabled = true
    mapView.isRotateEnabled = true
    mapView.isZoomEnabled = true
    mapView.isScrollEnabled = true
    mapView.showsCompass = true
    mapView.showsScale = true
    mapView.showsTraffic = false
    context.coordinator.weatherField = weather?.atmosphereField
    applyCamera(to: mapView, pitch: requestedPitch, animated: false)
    installWeatherOverlays(on: mapView, coordinator: context.coordinator)
    context.coordinator.targetID = target.id
    context.coordinator.resetToken = resetToken
    context.coordinator.pitchCommand = pitchCommand
    context.coordinator.showsTerrain3D = showsTerrain3D
    let initialCamera = camera(pitch: requestedPitch)
    let coordinator = context.coordinator
    DispatchQueue.main.async { [weak mapView] in
      // MKMapView is created with a zero-sized frame. Reapply the camera after
      // its first layout so MapKit cannot fall back to a whole-Japan view.
      mapView?.setCamera(initialCamera, animated: false)
      if let mapView {
        coordinator.scheduleAtmosphereProjection(for: mapView)
      }
    }
    return mapView
  }

  func updateUIView(_ mapView: MKMapView, context: Context) {
    context.coordinator.onHighAltitudeHandoff = onHighAltitudeHandoff
    if context.coordinator.showsTerrain3D != showsTerrain3D {
      context.coordinator.markLoading()
      configureMapAppearance(on: mapView)
      context.coordinator.showsTerrain3D = showsTerrain3D
    }
    if context.coordinator.overlayConfiguration != overlayConfiguration {
      context.coordinator.weatherField = weather?.atmosphereField
      installWeatherOverlays(on: mapView, coordinator: context.coordinator)
      context.coordinator.scheduleAtmosphereProjection(for: mapView)
    }
    if context.coordinator.targetID != target.id
        || context.coordinator.resetToken != resetToken {
      context.coordinator.markLoading()
      applyCamera(to: mapView, pitch: requestedPitch, animated: true)
      context.coordinator.targetID = target.id
      context.coordinator.resetToken = resetToken
      context.coordinator.pitchCommand = pitchCommand
    } else if context.coordinator.pitchCommand != pitchCommand {
      // Rebuild the camera from the requested target instead of mutating the
      // current camera. MapKit may internally replace the camera while
      // realistic-elevation tiles settle; mutating that transient camera can
      // leave the button selected while the visible map stays top-down.
      applyCamera(to: mapView, pitch: requestedPitch, animated: true)
      context.coordinator.pitchCommand = pitchCommand
    }
  }

  static func dismantleUIView(_ mapView: MKMapView, coordinator: Coordinator) {
    mapView.delegate = nil
    coordinator.invalidate()
  }

  private func applyCamera(
    to mapView: MKMapView,
    pitch: CGFloat,
    animated: Bool
  ) {
    if let zoomRange = cameraZoomRange() {
      mapView.cameraZoomRange = zoomRange
    }
    let nextCamera = camera(pitch: pitch)
    mapView.setCamera(nextCamera, animated: animated)

    // Realistic-elevation tiles may replace the camera while MapKit is
    // settling. This used to leave the 68-degree button selected while the
    // map itself silently returned to a top-down view. Reapply once after the
    // camera animation/layout pass, but only when MapKit did not keep the
    // requested pitch so ordinary two-finger interaction remains untouched.
    let retryCamera = camera(pitch: pitch)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak mapView] in
      guard let mapView,
            abs(mapView.camera.pitch - pitch) > 2 else { return }
      mapView.setCamera(retryCamera, animated: false)
    }
  }

  private func camera(pitch: CGFloat) -> MKMapCamera {
    let normalizedPitch = min(max(pitch, 0), 78)
    let baseDistance = max(target.distance, 450)
    // Apple Maps deliberately clamps high pitch at regional distances so the
    // horizon cannot cross the viewport. Move to a city-scale distance for
    // oblique buttons; the user can continue zooming and rotating from there.
    let effectiveDistance: CLLocationDistance
    effectiveDistance = min(baseDistance, maximumDistance(for: normalizedPitch))
    return MKMapCamera(
      lookingAtCenter: target.coordinate,
      fromDistance: effectiveDistance,
      pitch: normalizedPitch,
      heading: target.heading
    )
  }

  private func maximumDistance(for pitch: CGFloat) -> CLLocationDistance {
    // MapKit progressively removes pitch when the horizon would exceed its
    // renderable tile envelope. These limits are substantially higher than
    // the former city-only 6.5/11 km caps, yet remain inside the range where
    // iOS 17 still permits two-finger pitch. Tall-cloud inspection therefore
    // keeps an oblique spatial reference without silently snapping top-down.
    if pitch >= 72 { return 420_000 }
    if pitch >= 60 { return 850_000 }
    if pitch >= 30 { return 1_400_000 }
    return 8_000_000
  }

  private func cameraZoomRange() -> MKMapView.CameraZoomRange? {
    MKMapView.CameraZoomRange(
      minCenterCoordinateDistance: 450,
      // Do not turn the initial high-pitch safety distance into a gesture cap.
      // MapKit may progressively flatten the camera as the user zooms out, but
      // the map must remain free to reach the full regional/hemisphere view.
      maxCenterCoordinateDistance: 8_000_000
    )
  }

  private func configureMapAppearance(on mapView: MKMapView) {
    // Flyover is the iOS 17 MapKit surface that explicitly permits oblique
    // satellite imagery and 3D city geometry. The ordinary hybrid map provides
    // a useful flat comparison and makes the control's effect unambiguous.
    mapView.mapType = showsTerrain3D ? .hybridFlyover : .hybrid
    mapView.showsBuildings = showsTerrain3D
  }

  private func installWeatherOverlays(
    on mapView: MKMapView,
    coordinator: Coordinator
  ) {
    let old = mapView.overlays.filter {
      $0 is Regional3DAppleWeatherOverlay || $0 is JMANowcastTileOverlay
    }
    if !old.isEmpty { mapView.removeOverlays(old) }
    // The insertion order is intentional: rain is the lower curtain, cloud is
    // the canopy above it, and the exact radar palette is an opt-in diagnostic
    // layer above both. MapKit custom overlays remain geographically draped;
    // the true altitude separation lives in the RealityKit renderer.
    if let weather, showsRainLayer, let rainImage = weather.rainImage {
      mapView.addOverlay(
        Regional3DAppleWeatherOverlay(image: rainImage, mapRect: weather.mapRect),
        level: .aboveRoads
      )
    }
    if let weather, showsCloudLayer, let cloudImage = weather.cloudImage {
      mapView.addOverlay(
        Regional3DAppleWeatherOverlay(image: cloudImage, mapRect: weather.mapRect),
        level: .aboveRoads
      )
    }
    if let weather,
       showsDiagnosticRadar,
       let nowcastFrame = weather.nowcastFrame,
       weather.nowcastAlpha > 0.01 {
      mapView.addOverlay(
        JMANowcastTileOverlay(
          frame: nowcastFrame,
          displayAlpha: 0.72 * weather.nowcastAlpha
        ),
        level: .aboveRoads
      )
    }
    if let weather,
       showsSynopticOverlay,
       synopticOverlay != .none,
       let synopticImage {
      mapView.addOverlay(
        Regional3DAppleWeatherOverlay(image: synopticImage, mapRect: weather.mapRect),
        level: .aboveRoads
      )
    }
    coordinator.overlayConfiguration = overlayConfiguration
  }

  final class Coordinator: NSObject, MKMapViewDelegate {
    private let phase: Binding<Regional3DAppleMapPhase>
    private let currentCameraHandoff: Binding<Regional3DHybridCameraHandoff>
    private let projectedAtmosphere: Binding<[Regional3DAppleProjectedAtmosphereCell]>
    var onHighAltitudeHandoff: (Regional3DHybridCameraHandoff) -> Void
    var weatherField: Regional3DAppleAtmosphereField?
    var targetID: UUID?
    fileprivate var overlayConfiguration: OverlayConfiguration?
    var showsTerrain3D: Bool?
    var resetToken = -1
    var pitchCommand = -1
    private var loadGeneration = 0
    private var highAltitudeWorkItem: DispatchWorkItem?
    private var atmosphereProjectionWorkItem: DispatchWorkItem?
    private var didRequestHighAltitudeHandoff = false

    init(
      phase: Binding<Regional3DAppleMapPhase>,
      currentCameraHandoff: Binding<Regional3DHybridCameraHandoff>,
      projectedAtmosphere: Binding<[Regional3DAppleProjectedAtmosphereCell]>,
      onHighAltitudeHandoff: @escaping (Regional3DHybridCameraHandoff) -> Void
    ) {
      self.phase = phase
      self.currentCameraHandoff = currentCameraHandoff
      self.projectedAtmosphere = projectedAtmosphere
      self.onHighAltitudeHandoff = onHighAltitudeHandoff
    }

    func markLoading() {
      loadGeneration += 1
      publish(.loading, generation: loadGeneration)
    }

    func invalidate() {
      loadGeneration += 1
      highAltitudeWorkItem?.cancel()
      highAltitudeWorkItem = nil
      atmosphereProjectionWorkItem?.cancel()
      atmosphereProjectionWorkItem = nil
    }

    private func publish(
      _ nextPhase: Regional3DAppleMapPhase,
      generation: Int
    ) {
      // MKMapView can invoke its delegate while SwiftUI is updating the
      // representable. Defer Binding writes so AttributeGraph is never
      // re-entered from a MapKit layout/render callback.
      DispatchQueue.main.async { [weak self] in
        guard let self, self.loadGeneration == generation else { return }
        if self.phase.wrappedValue != nextPhase {
          self.phase.wrappedValue = nextPhase
        }
      }
    }

    func mapViewDidFinishLoadingMap(_ mapView: MKMapView) {
      scheduleAtmosphereProjection(for: mapView)
      // MapKit may never report fullyRendered=true when even one optional tile
      // is unavailable. Allow interaction after the base load while clearly
      // stating that high-detail tiles are still filling in.
      let generation = loadGeneration
      DispatchQueue.main.asyncAfter(deadline: .now() + 1.25) { [weak self] in
        guard let self,
              self.loadGeneration == generation,
              self.phase.wrappedValue == .loading else { return }
        self.publish(.partial, generation: generation)
      }
    }

    func mapViewDidFailLoadingMap(_ mapView: MKMapView, withError error: Error) {
      let nsError = error as NSError
      let wasCancelled = nsError.code == NSURLErrorCancelled
        || nsError.localizedDescription.localizedCaseInsensitiveContains("cancel")
        || nsError.localizedDescription.contains("キャンセル")

      // MapKit cancels superseded tile/region requests during a camera jump.
      // The already-rendered map remains usable, so do not replace it with a
      // fatal-looking error panel for this normal transition.
      if wasCancelled {
        publish(.partial, generation: loadGeneration)
      } else {
        publish(.failed(error.localizedDescription), generation: loadGeneration)
      }
    }

    func mapView(_ mapView: MKMapView, didFinishRenderingMap fullyRendered: Bool) {
      if fullyRendered {
        publish(.ready, generation: loadGeneration)
      }
    }

    func mapView(_ mapView: MKMapView, regionDidChangeAnimated animated: Bool) {
      let handoff = Regional3DHybridCameraHandoff(
        coordinate: mapView.camera.centerCoordinate,
        distance: mapView.camera.centerCoordinateDistance,
        pitch: mapView.camera.pitch,
        heading: mapView.camera.heading
      )
      DispatchQueue.main.async { [weak self] in
        self?.currentCameraHandoff.wrappedValue = handoff
      }
      scheduleAtmosphereProjection(for: mapView)
      scheduleHighAltitudeHandoffIfNeeded(for: mapView)
    }

    func scheduleAtmosphereProjection(for mapView: MKMapView) {
      atmosphereProjectionWorkItem?.cancel()
      let workItem = DispatchWorkItem { [weak self, weak mapView] in
        guard let self, let mapView, let field = self.weatherField else {
          self?.projectedAtmosphere.wrappedValue = []
          return
        }
        let screenBounds = mapView.bounds.insetBy(dx: -90, dy: -120)
        let visibleMapRect = mapView.visibleMapRect.intersection(field.mapRect)
        guard visibleMapRect.width > 0,
              visibleMapRect.height > 0,
              field.width > 1,
              field.height > 1 else {
          self.projectedAtmosphere.wrappedValue = []
          return
        }
        let distance = max(mapView.camera.centerCoordinateDistance, 1)
        let distanceScale = CGFloat(
          min(max(sqrt(180_000 / distance), 0.45), 1.70)
        )
        let pitchRadians = mapView.camera.pitch * .pi / 180
        let pitchAmount = CGFloat(sin(pitchRadians))
        let depthAmount = CGFloat(
          min(max((420_000 - distance) / 260_000, 0), 1)
        )
        // A top-down camera projects altitude onto the same screen position;
        // only an oblique camera should visibly separate canopy and ground.
        let altitudeOffset = 92 * pitchAmount * distanceScale
        var projected: [Regional3DAppleProjectedAtmosphereCell] = []
        projected.reserveCapacity(76)

        func fieldColumn(for mapX: Double) -> Int {
          let amount = (mapX - field.mapRect.minX) / max(field.mapRect.width, 1)
          return min(max(Int(floor(amount * Double(field.width - 1))), 0), field.width - 1)
        }
        func fieldRow(for mapY: Double) -> Int {
          let amount = (mapY - field.mapRect.minY) / max(field.mapRect.height, 1)
          return min(max(Int(floor(amount * Double(field.height - 1))), 0), field.height - 1)
        }

        let firstColumn = fieldColumn(for: visibleMapRect.minX)
        let lastColumn = fieldColumn(for: visibleMapRect.maxX)
        let firstRow = fieldRow(for: visibleMapRect.minY)
        let lastRow = fieldRow(for: visibleMapRect.maxY)
        let visibleColumnCount = max(lastColumn - firstColumn + 1, 1)
        let visibleRowCount = max(lastRow - firstRow + 1, 1)
        let targetCellCount = 64.0
        let selectionStep = max(
          Int(ceil(sqrt(
            Double(visibleColumnCount * visibleRowCount) / targetCellCount
          ))),
          1
        )
        let blockRadiusScale = CGFloat(
          min(1 + log2(Double(selectionStep)) * 0.11, 1.55)
        )

        // Choose one strongest cloud/rain sample from each visible block. At
        // close zoom this naturally reaches the source texture's fine grid;
        // at regional zoom it stays inside a fixed draw budget.
        for blockRow in stride(
          from: firstRow,
          through: lastRow,
          by: selectionStep
        ) {
          for blockColumn in stride(
            from: firstColumn,
            through: lastColumn,
            by: selectionStep
          ) {
            let blockLastRow = min(blockRow + selectionStep - 1, lastRow)
            let blockLastColumn = min(blockColumn + selectionStep - 1, lastColumn)
            var bestIndex: Int?
            var bestScore: Float = 0
            for row in blockRow...blockLastRow {
              for column in blockColumn...blockLastColumn {
                let index = row * field.width + column
                let cloud = Float(field.cloudSignal[index]) / 255
                let rain = Float(field.rainSignal[index]) / 255
                let score = max(cloud * 0.88, rain * 1.26)
                let hash = Float(
                  UInt32(truncatingIfNeeded: index &* 1_103_515_245 &+ 12_345) & 0xFFFF
                ) / Float(0xFFFF)
                let selectionScore = score + hash * 0.10
                if (cloud > 0.16 || rain > 0.022), selectionScore > bestScore {
                  bestScore = selectionScore
                  bestIndex = index
                }
              }
            }
            guard let bestIndex else { continue }
            let row = bestIndex / field.width
            let column = bestIndex % field.width
            let cloudSignal = Float(field.cloudSignal[bestIndex]) / 255
            let rainSignal = Float(field.rainSignal[bestIndex]) / 255
            let acceptance = Float(
              UInt32(truncatingIfNeeded: bestIndex &* 214_013 &+ 2_531_011) & 0xFFFF
            ) / Float(0xFFFF)
            let cloudAcceptance = 0.10 + cloudSignal * 0.25
            guard rainSignal > 0.022 || acceptance < cloudAcceptance else { continue }
            let mapPoint = MKMapPoint(
              x: field.mapRect.minX
                + Double(column) / Double(field.width - 1) * field.mapRect.width,
              y: field.mapRect.minY
                + Double(row) / Double(field.height - 1) * field.mapRect.height
            )
            let ground = mapView.convert(mapPoint.coordinate, toPointTo: mapView)
            guard screenBounds.contains(ground) else { continue }
            let radius = (15 + CGFloat(cloudSignal) * 28)
              * distanceScale
              * blockRadiusScale
            projected.append(
              Regional3DAppleProjectedAtmosphereCell(
                cloudPoint: CGPoint(x: ground.x, y: ground.y - altitudeOffset),
                groundPoint: ground,
                radius: radius,
                cloudSignal: cloudSignal,
                rainSignal: rainSignal,
                seed: Float(bestIndex % 997) / 997,
                depthAmount: depthAmount
              )
            )
          }
        }
        self.projectedAtmosphere.wrappedValue = projected
        self.atmosphereProjectionWorkItem = nil
      }
      atmosphereProjectionWorkItem = workItem
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.045, execute: workItem)
    }

    private func scheduleHighAltitudeHandoffIfNeeded(for mapView: MKMapView) {
      let enterDistance: CLLocationDistance = 650_000
      let cancelDistance: CLLocationDistance = 520_000
      let distance = mapView.camera.centerCoordinateDistance
      if distance < cancelDistance {
        highAltitudeWorkItem?.cancel()
        highAltitudeWorkItem = nil
        didRequestHighAltitudeHandoff = false
        return
      }
      guard distance >= enterDistance,
            !didRequestHighAltitudeHandoff,
            highAltitudeWorkItem == nil else { return }

      let workItem = DispatchWorkItem { [weak self, weak mapView] in
        guard let self, let mapView,
              mapView.camera.centerCoordinateDistance >= enterDistance,
              !self.didRequestHighAltitudeHandoff else {
          self?.highAltitudeWorkItem = nil
          return
        }
        self.didRequestHighAltitudeHandoff = true
        self.highAltitudeWorkItem = nil
        self.onHighAltitudeHandoff(
          Regional3DHybridCameraHandoff(
            coordinate: mapView.camera.centerCoordinate,
            distance: mapView.camera.centerCoordinateDistance,
            pitch: mapView.camera.pitch,
            heading: mapView.camera.heading
          )
        )
      }
      highAltitudeWorkItem = workItem
      // Avoid switching on a transient pinch overshoot. Once the user holds a
      // genuinely regional view, RealityKit takes over before MapKit's pitch
      // clamp becomes the interaction bottleneck.
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: workItem)
    }

    func mapView(_ mapView: MKMapView, rendererFor overlay: MKOverlay) -> MKOverlayRenderer {
      if let weatherOverlay = overlay as? Regional3DAppleWeatherOverlay {
        return Regional3DAppleWeatherRenderer(overlay: weatherOverlay)
      }
      if let nowcastOverlay = overlay as? JMANowcastTileOverlay {
        let renderer = MKTileOverlayRenderer(tileOverlay: nowcastOverlay)
        renderer.alpha = nowcastOverlay.displayAlpha
        return renderer
      }
      return MKOverlayRenderer(overlay: overlay)
    }
  }
}

/// One continuous georeferenced weather image. MapKit performs its own
/// viewport tiling inside `MKOverlayRenderer`, so adjacent Flyover regions use
/// exactly the same transform and cannot expose application-created seams.
private final class Regional3DAppleWeatherOverlay: NSObject, MKOverlay {
  let image: UIImage
  let boundingMapRect: MKMapRect

  var coordinate: CLLocationCoordinate2D {
    MKMapPoint(x: boundingMapRect.midX, y: boundingMapRect.midY).coordinate
  }

  init(image: CGImage, mapRect: MKMapRect) {
    self.image = UIImage(cgImage: image)
    self.boundingMapRect = mapRect
    super.init()
  }
}

private final class Regional3DAppleWeatherRenderer: MKOverlayRenderer {
  private let weatherOverlay: Regional3DAppleWeatherOverlay

  init(overlay: Regional3DAppleWeatherOverlay) {
    self.weatherOverlay = overlay
    super.init(overlay: overlay)
  }

  override func canDraw(_ mapRect: MKMapRect, zoomScale: MKZoomScale) -> Bool {
    true
  }

  override func draw(
    _ mapRect: MKMapRect,
    zoomScale: MKZoomScale,
    in context: CGContext
  ) {
    guard !weatherOverlay.boundingMapRect.intersection(mapRect).isNull else { return }
    let destination = rect(for: weatherOverlay.boundingMapRect)
    context.saveGState()
    context.interpolationQuality = .high
    context.setShouldAntialias(false)
    context.setAllowsAntialiasing(false)
    UIGraphicsPushContext(context)
    weatherOverlay.image.draw(in: destination, blendMode: .copy, alpha: 1)
    UIGraphicsPopContext()
    context.restoreGState()
  }
}

private enum Regional3DAppleWeatherTileError: Error {
  case imageCreationFailed
}

/// Split the immutable weather texture into the same Web-Mercator
/// `MKTileOverlay` path already used by the JMA radar. This avoids bitmap
/// renderer lifecycle differences while Flyover changes camera and elevation
/// tiles, keeping clouds and rain geographically locked at every zoom level.
private final class Regional3DAppleWeatherTileOverlay: MKTileOverlay {
  let image: CGImage
  let mapRect: MKMapRect
  private let cache = NSCache<NSString, NSData>()
  private let renderQueue: OperationQueue = {
    let queue = OperationQueue()
    queue.name = "Regional3DAppleWeatherTileOverlay"
    queue.qualityOfService = .userInitiated
    queue.maxConcurrentOperationCount = 3
    return queue
  }()

  init(image: CGImage, mapRect: MKMapRect) {
    self.image = image
    self.mapRect = mapRect
    super.init(urlTemplate: nil)
    minimumZ = 2
    maximumZ = 22
    tileSize = CGSize(width: 256, height: 256)
    canReplaceMapContent = false
  }

  override func loadTile(
    at path: MKTileOverlayPath,
    result: @escaping (Data?, (any Error)?) -> Void
  ) {
    let key = "\(path.z)/\(path.x)/\(path.y)" as NSString
    if let cached = cache.object(forKey: key) {
      result(cached as Data, nil)
      return
    }
    let tileMapRect = Self.mapRect(for: path)
    let intersection = mapRect.intersection(tileMapRect)
    guard !intersection.isNull, !intersection.isEmpty else {
      result(nil, nil)
      return
    }

    renderQueue.addOperation { [image, mapRect, weak self] in
      guard let self else {
        result(nil, CancellationError())
        return
      }
      guard let data = Self.renderTile(
        image: image,
        imageMapRect: mapRect,
        tileMapRect: tileMapRect
      ) else {
        result(nil, Regional3DAppleWeatherTileError.imageCreationFailed)
        return
      }
      self.cache.setObject(data as NSData, forKey: key, cost: data.count)
      result(data, nil)
    }
  }

  private static func mapRect(for path: MKTileOverlayPath) -> MKMapRect {
    let tileCount = pow(2, Double(path.z))
    let width = MKMapRect.world.width / tileCount
    let height = MKMapRect.world.height / tileCount
    return MKMapRect(
      x: Double(path.x) * width,
      y: Double(path.y) * height,
      width: width,
      height: height
    )
  }

  private static func renderTile(
    image: CGImage,
    imageMapRect: MKMapRect,
    tileMapRect: MKMapRect
  ) -> Data? {
    let intersection = imageMapRect.intersection(tileMapRect)
    guard !intersection.isNull, !intersection.isEmpty else { return nil }
    let outputSize = 256
    guard let context = CGContext(
      data: nil,
      width: outputSize,
      height: outputSize,
      bitsPerComponent: 8,
      bytesPerRow: outputSize * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        | CGBitmapInfo.byteOrder32Big.rawValue
    ) else { return nil }

    let output = Double(outputSize)
    // Every tile uses one continuous image-to-Web-Mercator transform. Cropping
    // each tile to integer source pixels produced slightly different edge
    // transforms and exposed bright seams when Flyover pitched the map.
    let destination = CGRect(
      x: (imageMapRect.minX - tileMapRect.minX) / tileMapRect.width * output,
      y: (imageMapRect.minY - tileMapRect.minY) / tileMapRect.height * output,
      width: imageMapRect.width / tileMapRect.width * output,
      height: imageMapRect.height / tileMapRect.height * output
    )
    context.interpolationQuality = .high
    context.setShouldAntialias(true)
    context.clip(to: CGRect(x: 0, y: 0, width: outputSize, height: outputSize))
    // This top-down bitmap path matches the working JMA tile derivation.
    // Do not flip individual children; doing so moves the weather north/south
    // whenever MapKit crosses a zoom boundary.
    context.draw(image, in: destination)
    guard let rendered = context.makeImage(),
          let data = UIImage(cgImage: rendered).pngData() else { return nil }
    return data
  }
}
