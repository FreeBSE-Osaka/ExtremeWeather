import ArcGIS
import CoreLocation
import MapKit
import simd
import SwiftUI
import UIKit

/// Builds a WGS84 weather image for ArcGIS itself to place on the globe.
///
/// The standalone weather renderer uses a Web-Mercator box because it owns
/// both the map and its camera. ArcGIS owns a curved WGS84 globe, so compositing
/// that same box above SceneView cannot share ArcGIS's depth buffer. A native
/// ImageOverlay keeps high-altitude clouds registered to the globe and clipped
/// by its horizon.
private enum Regional3DArcGISWeatherOverlayRenderer {
  static let rainOverlayID = "regional-weather-rain-volume"
  static let farCloudOverlayID = "regional-weather-cloud-far"
  static let nearCloudOverlayID = "regional-weather-cloud-near"

  struct Images {
    let clouds: UIImage?
    let cloudShadows: UIImage?
    let rain: UIImage?
  }

  struct WeatherFocus {
    let coordinate: CLLocationCoordinate2D
    let rainMMH: Float
    let usesJMANowcast: Bool
  }

  private struct VolumeSeed {
    let row: Int
    let column: Int
    let latitude: Double
    let longitude: Double
    let canopy: Float
    let lowCloud: Float
    let middleCloud: Float
    let highCloud: Float
    let rainMMH: Float
    let score: Float
  }

  static func makeImages(
    frame: RegionalWeatherFrame,
    observation: RegionalHimawariObservation?,
    nowcast: RegionalJMANowcastObservation?,
    observationWeight: Float,
    showsClouds: Bool,
    showsPrecipitation: Bool
  ) -> Images {
    // This immutable globe canopy is generated only once.  At 512 px the
    // 70-degree domain blurred a narrow JMA core into roughly 14 km texels;
    // 768 preserves its geographic shape while remaining a small, bounded
    // allocation compared with the per-frame Metal volume.
    let width = 768
    let height = 604
    let pixelCount = width * height
    var cloudPixels = [UInt8](repeating: 0, count: width * height * 4)
    var shadowPixels = [UInt8](repeating: 0, count: width * height * 4)
    var rainPixels = [UInt8](repeating: 0, count: width * height * 4)
    var canopyField = [Float](repeating: 0, count: pixelCount)
    var rainField = [Float](repeating: 0, count: pixelCount)
    var coverageField = [Float](repeating: 0, count: pixelCount)
    var hasClouds = false
    var hasShadows = false
    var hasRain = false
    let observationWeight = min(max(observationWeight, 0), 1)
    // The presentation layer already supplies the exact 0...+3 h observation
    // hand-off weight. Comparing a live JMA timestamp with a model cycle's
    // nominal valid time can incorrectly reduce present radar to zero.
    let rainObservationWeight = nowcast == nil ? 0 : observationWeight

    // First produce a smooth meteorological field. Texturing is deliberately
    // deferred to the next pass so noise changes the cloud edge and light, not
    // the underlying satellite/radar position.
    for row in 0..<height {
      let latitudeAmount = Double(row) / Double(height - 1)
      let latitude = Regional3DMapDomain.northLatitude
        + (Regional3DMapDomain.southLatitude - Regional3DMapDomain.northLatitude)
          * latitudeAmount

      for column in 0..<width {
        let longitudeAmount = Double(column) / Double(width - 1)
        let longitude = Regional3DMapDomain.westLongitude
          + (Regional3DMapDomain.eastLongitude - Regional3DMapDomain.westLongitude)
            * longitudeAmount
        let index = row * width + column
        let rainMMH = effectiveRainMMH(
          frame: frame,
          nowcast: showsPrecipitation ? nowcast : nil,
          nowcastWeight: rainObservationWeight,
          expandsNowcastForCloud: true,
          latitude: latitude,
          longitude: longitude
        )
        rainField[index] = rainMMH
        guard showsClouds else { continue }
        let modelCloud = frameSample(
          frame.totalCloud,
          frame: frame,
          latitude: latitude,
          longitude: longitude,
          normalizesPercent: true
        )
        let observedCloud = observationSample(
          observation,
          latitude: latitude,
          longitude: longitude
        )
        let blendedCloud = observedCloud.map {
          modelCloud + ($0 - modelCloud) * observationWeight
        } ?? modelCloud
        let rainSupport = smoothstep(0.4, 32, rainMMH)
        canopyField[index] = min(max(max(blendedCloud, rainSupport * 0.88), 0), 1)
      }
    }

#if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--arcgis-hokkaido-test"),
       let maximumIndex = rainField.indices.max(by: { rainField[$0] < rainField[$1] }) {
      let maximumRow = maximumIndex / width
      let maximumColumn = maximumIndex % width
      let maximumLatitude = Regional3DMapDomain.northLatitude
        + (Regional3DMapDomain.southLatitude - Regional3DMapDomain.northLatitude)
          * Double(maximumRow) / Double(height - 1)
      let maximumLongitude = Regional3DMapDomain.westLongitude
        + (Regional3DMapDomain.eastLongitude - Regional3DMapDomain.westLongitude)
          * Double(maximumColumn) / Double(width - 1)
      print(String(
        format: "ArcGIS canopy rain weight %.3f max %.1f mm/h at %.3f, %.3f",
        rainObservationWeight,
        rainField[maximumIndex],
        maximumLatitude,
        maximumLongitude
      ))
      if let focus = hokkaidoWeatherFocus(frame: frame, nowcast: nowcast) {
        let focusRow = min(max(Int(round(
          (Regional3DMapDomain.northLatitude - focus.coordinate.latitude)
            / (Regional3DMapDomain.northLatitude - Regional3DMapDomain.southLatitude)
            * Double(height - 1)
        )), 0), height - 1)
        let focusColumn = min(max(Int(round(
          (focus.coordinate.longitude - Regional3DMapDomain.westLongitude)
            / (Regional3DMapDomain.eastLongitude - Regional3DMapDomain.westLongitude)
            * Double(width - 1)
        )), 0), width - 1)
        let directRain = effectiveRainMMH(
          frame: frame,
          nowcast: nowcast,
          nowcastWeight: rainObservationWeight,
          expandsNowcastForCloud: true,
          latitude: focus.coordinate.latitude,
          longitude: focus.coordinate.longitude
        )
        print(String(
          format: "ArcGIS canopy Hokkaido direct %.1f nearest %.1f mm/h cell %d,%d",
          directRain,
          rainField[focusRow * width + focusColumn],
          focusRow,
          focusColumn
        ))
      }
    }
#endif

    // Erode only the perimeter with geographic, multi-octave value noise.
    // Dense satellite cores stay continuous while their edge gains natural
    // billows instead of either model-grid squares or repeating sine bands.
    for row in 0..<height {
      for column in 0..<width {
        let index = row * width + column
        let canopy = canopyField[index]
        guard canopy > 0.018 else { continue }
        let x = Float(column)
        let y = Float(row)
        let warp = fractalNoise(x: x * 0.012, y: y * 0.012, seed: 0xA341_316C)
        let broad = fractalNoise(
          x: x * 0.026 + warp * 2.8,
          y: y * 0.026 - warp * 2.1,
          seed: 0xC801_3EA4
        )
        let detail = fractalNoise(x: x * 0.094, y: y * 0.094, seed: 0xAD90_7A31)
        // The normalized IR image retains a weak warm-surface floor.  Raising
        // the cutoff and using a steeper curve keeps that floor transparent
        // instead of turning an entire rainy region into a white veil.
        let base = pow(smoothstep(0.14, 0.94, canopy), 1.18)
        let edgeBand = 1 - smoothstep(0.46, 0.88, base)
        let coreBand = smoothstep(0.30, 0.82, base)
        let coreTexture = 1
          + (broad - 0.50) * 0.32 * coreBand
          + (detail - 0.50) * 0.10 * coreBand
        coverageField[index] = min(max(
          base * coreTexture
            + (broad - 0.50) * 0.34 * edgeBand
            + (detail - 0.50) * 0.09 * edgeBand,
          0
        ), 1)
      }
    }

    for row in 0..<height {
      let latitudeAmount = Double(row) / Double(height - 1)
      let edgeY = min(latitudeAmount, 1 - latitudeAmount)
      for column in 0..<width {
        let longitudeAmount = Double(column) / Double(width - 1)
        let edgeX = min(longitudeAmount, 1 - longitudeAmount)
        let domainFade = smoothstep(0, 0.035, Float(min(edgeX, edgeY)))
        let index = row * width + column
        // RasterLayer and its world file use the conventional north-first
        // image order. Keep each output row aligned with the meteorological
        // grid so row zero maps to the northern edge of the WGS84 extent.
        let offset = (row * width + column) * 4
        let rainSignal = smoothstep(0.35, 55, rainField[index])

        if showsPrecipitation, rainSignal > 0.006 {
          let rainTexture = fractalNoise(
            x: Float(column) * 0.060,
            y: Float(row) * 0.060,
            seed: 0x7E95_761D
          )
          let rainAlpha = min(
            smoothstep(0.01, 0.92, rainSignal)
              * (0.10 + rainSignal * 0.12)
              * (0.84 + rainTexture * 0.16)
              * domainFade,
            0.22
          )
          writePremultipliedPixel(
            red: 0.11,
            green: 0.18,
            blue: 0.23,
            alpha: rainAlpha,
            into: &rainPixels,
            at: offset
          )
          hasRain = true
        }

        guard showsClouds else { continue }
        let coverage = coverageField[index]
        guard coverage > 0.006 else { continue }
        let left = coverageField[row * width + max(column - 2, 0)]
        let right = coverageField[row * width + min(column + 2, width - 1)]
        let up = coverageField[max(row - 2, 0) * width + column]
        let down = coverageField[min(row + 2, height - 1) * width + column]
        let sunFacing = min(max((left - right) * 0.75 + (down - up) * 0.52, -0.16), 0.16)
        let detail = fractalNoise(
          x: Float(column) * 0.105,
          y: Float(row) * 0.105,
          seed: 0xB529_7A4D
        )
        let illumination = fractalNoise(
          x: Float(column) * 0.055 + 1.7,
          y: Float(row) * 0.055 - 2.3,
          seed: 0x68E3_1DA4
        )
        let micro = fractalNoise(
          x: Float(column) * 0.315 - 4.1,
          y: Float(row) * 0.315 + 3.4,
          seed: 0x1B56_C4E9
        )
        let canopy = canopyField[index]
        let shade = min(max(
          0.77
            + pow(canopy, 0.82) * 0.17
            + (illumination - 0.50) * 0.21
            + (detail - 0.50) * 0.13
            + (micro - 0.50) * 0.10
            + sunFacing
            - rainSignal * 0.10,
          0.56
        ), 0.98)
        let cloudAlpha = min(
          pow(coverage, 1.06)
            * (0.22 + pow(canopy, 0.74) * 0.58)
            * (0.82 + illumination * 0.22)
            * (0.91 + micro * 0.18)
            * domainFade,
          0.76
        )
        writePremultipliedPixel(
          red: min(shade * 1.018, 1),
          green: min(shade * 1.010, 1),
          blue: min(shade * 0.995, 1),
          alpha: cloudAlpha,
          into: &cloudPixels,
          at: offset
        )
        hasClouds = true

        // A displaced, soft ground shadow supplies depth at orbital height.
        // The native 3D puffs add actual parallax below the regional LOD.
        let shadowRow = max(row - 7, 0)
        let shadowColumn = max(column - 5, 0)
        let shadowSource = shadowRow * width + shadowColumn
        let sourceCoverage = coverageField[shadowSource]
        let sourceRain = smoothstep(0.35, 55, rainField[shadowSource])
        let shadowAlpha = min(
          sourceCoverage * (0.045 + sourceRain * 0.085) * domainFade,
          0.13
        )
        if shadowAlpha > 0.003 {
          writePremultipliedPixel(
            red: 0.045,
            green: 0.070,
            blue: 0.090,
            alpha: shadowAlpha,
            into: &shadowPixels,
            at: offset
          )
          hasShadows = true
        }
      }
    }

    return Images(
      clouds: makeImage(pixels: cloudPixels, width: width, height: height, hasContent: hasClouds),
      cloudShadows: makeImage(
        pixels: shadowPixels,
        width: width,
        height: height,
        hasContent: hasShadows
      ),
      rain: makeImage(pixels: rainPixels, width: width, height: height, hasContent: hasRain)
    )
  }

  static func makeGraphicsOverlays(
    frame: RegionalWeatherFrame,
    observation: RegionalHimawariObservation?,
    nowcast: RegionalJMANowcastObservation?,
    observationWeight: Float,
    quality: Regional3DRenderQuality,
    showsClouds: Bool,
    showsPrecipitation: Bool
  ) -> [GraphicsOverlay] {
    let rainOverlay = GraphicsOverlay()
    rainOverlay.id = rainOverlayID
    rainOverlay.sceneProperties.surfacePlacement = .absolute
    rainOverlay.renderingMode = .dynamic

    let farCloudOverlay = GraphicsOverlay()
    farCloudOverlay.id = farCloudOverlayID
    farCloudOverlay.sceneProperties.surfacePlacement = .absolute
    farCloudOverlay.renderingMode = .dynamic

    let nearCloudOverlay = GraphicsOverlay()
    nearCloudOverlay.id = nearCloudOverlayID
    nearCloudOverlay.sceneProperties.surfacePlacement = .absolute
    nearCloudOverlay.renderingMode = .dynamic

    guard showsClouds || showsPrecipitation,
          frame.width > 1,
          frame.height > 1 else {
      return [rainOverlay, farCloudOverlay, nearCloudOverlay]
    }

    let configuration: (step: Int, perBucket: Int, maxSeeds: Int, maxClusterSprites: Int)
    switch quality {
    case .detailed:
      configuration = (3, 8, 100, 4)
    case .automatic:
      configuration = (3, 6, 80, 3)
    case .light:
      configuration = (6, 3, 40, 2)
    }

    var seedsByBucket: [Int: [VolumeSeed]] = [:]
    let observationWeight = min(max(observationWeight, 0), 1)
    let rainObservationWeight = nowcast == nil ? 0 : observationWeight
    for row in stride(from: 0, to: frame.height, by: configuration.step) {
      let latitude = frame.latitude(forRow: row)
      guard (5...52).contains(latitude) else { continue }
      for column in stride(from: 0, to: frame.width, by: configuration.step) {
        let longitude = frame.longitude(forColumn: column)
        guard (105...165).contains(longitude) else { continue }
        let rainMMH = effectiveRainMMH(
          frame: frame,
          nowcast: showsPrecipitation ? nowcast : nil,
          nowcastWeight: rainObservationWeight,
          expandsNowcastForCloud: false,
          latitude: latitude,
          longitude: longitude
        )
        let modelCloud = frameSample(
          frame.totalCloud,
          frame: frame,
          latitude: latitude,
          longitude: longitude,
          normalizesPercent: true
        )
        let observedCloud = observationSample(
          observation,
          latitude: latitude,
          longitude: longitude
        )
        let blendedCloud = observedCloud.map {
          modelCloud + ($0 - modelCloud) * observationWeight
        } ?? modelCloud
        let rainSignal = smoothstep(0.4, 35, rainMMH)
        let canopy = min(max(max(blendedCloud, rainSignal * 0.90), 0), 1)
        guard canopy >= 0.38 || rainMMH >= 0.45 else { continue }

        let lowCloud = frameSample(
          frame.lowCloud,
          frame: frame,
          latitude: latitude,
          longitude: longitude,
          normalizesPercent: true
        )
        let middleCloud = frameSample(
          frame.middleCloud,
          frame: frame,
          latitude: latitude,
          longitude: longitude,
          normalizesPercent: true
        )
        let highCloud = frameSample(
          frame.highCloud,
          frame: frame,
          latitude: latitude,
          longitude: longitude,
          normalizesPercent: true
        )
        let score = canopy * 0.78
          + rainSignal * 0.86
          + max(middleCloud, highCloud) * 0.16
        // Smaller geographic buckets distribute the fixed graphics budget
        // across a storm system instead of keeping only a few cells from an
        // entire 5-degree Hokkaido block.
        let latitudeBucket = Int((latitude - 5) / 2.5)
        let longitudeBucket = Int((longitude - 105) / 2.5)
        let bucket = latitudeBucket * 64 + longitudeBucket
        seedsByBucket[bucket, default: []].append(VolumeSeed(
          row: row,
          column: column,
          latitude: latitude,
          longitude: longitude,
          canopy: canopy,
          lowCloud: lowCloud,
          middleCloud: middleCloud,
          highCloud: highCloud,
          rainMMH: rainMMH,
          score: score
        ))
      }
    }

    // The JMA nowcast is much finer than the GFS cloud grid. A narrow intense
    // rain core can fall entirely between the strided GFS sample points, which
    // used to leave the reported maximum-rain location visually empty. Keep
    // the strongest live-radar cell in every 2.5-degree bucket, then let the
    // shared graphics budget rank it alongside the satellite/model canopy.
    if frame.forecastHour == 0,
       let nowcast,
       nowcast.width > 1,
       nowcast.height > 1,
       nowcast.rainSignal.count == nowcast.width * nowcast.height {
      typealias NowcastCandidate = (
        row: Int,
        column: Int,
        latitude: Double,
        longitude: Double,
        signal: Float
      )
      // Preserve the strongest point in each roughly 40 km radar cell. The
      // former single winner per 2.5-degree bucket made an intense rain area
      // look like one isolated toy cloud even when adjacent radar cells were
      // active.
      var candidates: [Int: NowcastCandidate] = [:]
      for row in 0..<nowcast.height {
        let latitude = nowcast.latitude(forRow: row)
        guard (5...52).contains(latitude) else { continue }
        for column in 0..<nowcast.width {
          let longitude = nowcast.longitude(forColumn: column)
          guard (105...165).contains(longitude) else { continue }
          let signal = nowcast.rainSignal[row * nowcast.width + column]
          guard signal > 0.01 else { continue }
          let radarLatitudeBucket = Int((latitude - 5) / 0.4)
          let radarLongitudeBucket = Int((longitude - 105) / 0.4)
          let radarBucket = radarLatitudeBucket * 256 + radarLongitudeBucket
          if signal > (candidates[radarBucket]?.signal ?? 0) {
            candidates[radarBucket] = (
              row: row,
              column: column,
              latitude: latitude,
              longitude: longitude,
              signal: signal
            )
          }
        }
      }

      for candidate in candidates.values {
        let latitudeBucket = Int((candidate.latitude - 5) / 2.5)
        let longitudeBucket = Int((candidate.longitude - 105) / 2.5)
        let bucket = latitudeBucket * 64 + longitudeBucket
        let rainMMH = nowcastRainMMH(candidate.signal)
        let rainSignal = smoothstep(0.4, 35, rainMMH)
        let modelCloud = frameSample(
          frame.totalCloud,
          frame: frame,
          latitude: candidate.latitude,
          longitude: candidate.longitude,
          normalizesPercent: true
        )
        let observedCloud = observationSample(
          observation,
          latitude: candidate.latitude,
          longitude: candidate.longitude
        )
        let blendedCloud = observedCloud.map {
          modelCloud + ($0 - modelCloud) * observationWeight
        } ?? modelCloud
        let canopy = min(max(max(blendedCloud, rainSignal * 0.94), 0), 1)
        let lowCloud = frameSample(
          frame.lowCloud,
          frame: frame,
          latitude: candidate.latitude,
          longitude: candidate.longitude,
          normalizesPercent: true
        )
        let middleCloud = frameSample(
          frame.middleCloud,
          frame: frame,
          latitude: candidate.latitude,
          longitude: candidate.longitude,
          normalizesPercent: true
        )
        let highCloud = frameSample(
          frame.highCloud,
          frame: frame,
          latitude: candidate.latitude,
          longitude: candidate.longitude,
          normalizesPercent: true
        )
        seedsByBucket[bucket, default: []].append(VolumeSeed(
          row: candidate.row + 10_000,
          column: candidate.column + 10_000,
          latitude: candidate.latitude,
          longitude: candidate.longitude,
          canopy: canopy,
          lowCloud: lowCloud,
          middleCloud: middleCloud,
          highCloud: highCloud,
          rainMMH: rainMMH,
          score: canopy * 0.78
            + rainSignal * 1.08
            + max(middleCloud, highCloud) * 0.16
        ))
      }
    }

    var selectedSeeds: [VolumeSeed] = []
    for bucketSeeds in seedsByBucket.values {
      selectedSeeds.append(contentsOf: bucketSeeds
        .sorted { $0.score > $1.score }
        .prefix(configuration.perBucket))
    }
    selectedSeeds.sort { $0.score > $1.score }
    if selectedSeeds.count > configuration.maxSeeds {
      selectedSeeds.removeSubrange(configuration.maxSeeds...)
    }

    var farCloudGraphics: [Graphic] = []
    var nearCloudGraphics: [Graphic] = []
    var rainGraphics: [Graphic] = []
    farCloudGraphics.reserveCapacity(selectedSeeds.count)
    nearCloudGraphics.reserveCapacity(selectedSeeds.count * configuration.maxClusterSprites)
    rainGraphics.reserveCapacity(selectedSeeds.count * 2)
    let farCloudSprites = showsClouds
      ? ["StormDeckSprite", "StormShelfSprite"].compactMap(UIImage.init(named:))
      : []
    let nearCloudSprites = showsClouds
      ? ["StormDeckSprite", "StormShelfSprite", "StormCloudSpriteVariant"]
        .compactMap(UIImage.init(named:))
      : []
    let rainCurtainSprite = showsPrecipitation ? makeRainCurtainImage() : nil
    let clusterOffsets: [(latitude: Double, longitude: Double, height: Double)] = [
      (0, 0, 0),
      (-0.075, -0.115, 0.08),
      (0.065, 0.125, 0.16),
      (0.12, -0.035, 0.24)
    ]

    for seed in selectedSeeds {
      let rainSignal = smoothstep(0.4, 35, seed.rainMMH)
      let convective = max(rainSignal, seed.highCloud * 0.74, seed.middleCloud * 0.45)
      let cloudBase = 1_150 + Double(seed.lowCloud) * 950 + Double(rainSignal) * 650
      let cloudHeight = 2_900
        + Double(convective) * 7_200
        + Double(seed.middleCloud) * 1_500

      if !farCloudSprites.isEmpty, !nearCloudSprites.isEmpty {
        let farVariant = min(
          Int(random(seed.row, seed.column, 81) * Float(farCloudSprites.count)),
          farCloudSprites.count - 1
        )
        let farAltitude = cloudBase + cloudHeight * 0.27
        let farSymbol = cloudBillboardSymbol(
          image: farCloudSprites[farVariant],
          width: CGFloat(
            82 + seed.canopy * 42 + rainSignal * 38
              + random(seed.row, seed.column, 82) * 18
          ),
          opacity: min(max(0.58 + seed.canopy * 0.18 + rainSignal * 0.08, 0.58), 0.84),
          angle: (random(seed.row, seed.column, 83) - 0.5) * 4
        )
        farCloudGraphics.append(Graphic(
          geometry: Point(
            x: seed.longitude,
            y: seed.latitude,
            z: farAltitude,
            spatialReference: .wgs84
          ),
          symbol: farSymbol
        ))

        let requestedClusterCount: Int
        if rainSignal >= 0.50 {
          requestedClusterCount = configuration.maxClusterSprites
        } else if seed.canopy >= 0.66 || rainSignal >= 0.18 {
          requestedClusterCount = min(configuration.maxClusterSprites, 2)
        } else {
          requestedClusterCount = 1
        }

        for spriteIndex in 0..<requestedClusterCount {
          let offset = clusterOffsets[spriteIndex]
          let jitterLatitude = Double(
            random(seed.row, seed.column, spriteIndex * 17 + 1) - 0.5
          ) * 0.055
          let jitterLongitude = Double(
            random(seed.row, seed.column, spriteIndex * 17 + 2) - 0.5
          ) * 0.075
          let sizeNoise = random(seed.row, seed.column, spriteIndex * 17 + 3)
          let variantSeed = Int(random(
            seed.row,
            seed.column,
            spriteIndex * 17 + 4
          ) * Float(nearCloudSprites.count))
          let variantIndex = (variantSeed + spriteIndex) % nearCloudSprites.count
          let widthScale = max(1 - Float(spriteIndex) * 0.09, 0.72)
          let altitude = cloudBase
            + cloudHeight * (0.24 + offset.height)
            + Double(random(seed.row, seed.column, spriteIndex * 17 + 6)) * 420
          let symbol = cloudBillboardSymbol(
            image: nearCloudSprites[variantIndex],
            width: CGFloat(
              (168 + seed.canopy * 54 + rainSignal * 68 + sizeNoise * 30) * widthScale
            ),
            opacity: min(
              max(0.66 + seed.canopy * 0.14 + rainSignal * 0.10, 0.66),
              0.90
            ),
            angle: (random(seed.row, seed.column, spriteIndex * 17 + 7) - 0.5) * 5
          )
          nearCloudGraphics.append(Graphic(
            geometry: Point(
              x: seed.longitude + offset.longitude + jitterLongitude,
              y: seed.latitude + offset.latitude + jitterLatitude,
              z: altitude,
              spatialReference: .wgs84
            ),
            symbol: symbol
          ))
        }
      }

      guard let rainCurtainSprite, seed.rainMMH >= 0.45 else { continue }
      let curtainCount = rainSignal >= 0.50 ? 2 : 1
      for curtainIndex in 0..<curtainCount {
        let jitterLatitude = Double(
          random(seed.row, seed.column, curtainIndex * 13 + 31) - 0.5
        ) * 0.14
        let jitterLongitude = Double(
          random(seed.row, seed.column, curtainIndex * 13 + 32) - 0.5
        ) * 0.18
        let sizeNoise = random(seed.row, seed.column, curtainIndex * 13 + 33)
        let symbol = rainBillboardSymbol(
          image: rainCurtainSprite,
          width: CGFloat(102 + rainSignal * 58 + sizeNoise * 30),
          opacity: min(max(0.18 + rainSignal * 0.24, 0.18), 0.42)
        )
        rainGraphics.append(Graphic(
          geometry: Point(
            x: seed.longitude + jitterLongitude,
            y: seed.latitude + jitterLatitude,
            z: max(cloudBase * 0.48, 760),
            spatialReference: .wgs84
          ),
          symbol: symbol
        ))
      }
    }

    rainOverlay.addGraphics(rainGraphics)
    farCloudOverlay.addGraphics(farCloudGraphics)
    nearCloudOverlay.addGraphics(nearCloudGraphics)
    return [rainOverlay, farCloudOverlay, nearCloudOverlay]
  }

  private static func cloudBillboardSymbol(
    image: UIImage,
    width: CGFloat,
    opacity: Float,
    angle: Float
  ) -> PictureMarkerSymbol {
    let aspectRatio = max(image.size.width / max(image.size.height, 1), 1)
    let marker = PictureMarkerSymbol(image: image)
    marker.width = width
    marker.height = width / aspectRatio
    marker.opacity = opacity
    marker.angle = angle
    marker.angleAlignment = .map
    return marker
  }

  private static func rainBillboardSymbol(
    image: UIImage,
    width: CGFloat,
    opacity: Float
  ) -> PictureMarkerSymbol {
    let aspectRatio = max(image.size.width / max(image.size.height, 1), 0.1)
    let marker = PictureMarkerSymbol(image: image)
    marker.width = width
    marker.height = width / aspectRatio
    marker.opacity = opacity
    marker.angleAlignment = .map
    return marker
  }

  private static func makeRainCurtainImage() -> UIImage {
    let size = CGSize(width: 180, height: 320)
    let format = UIGraphicsImageRendererFormat()
    format.opaque = false
    format.scale = 1
    return UIGraphicsImageRenderer(size: size, format: format).image { context in
      let graphics = context.cgContext
      graphics.setLineCap(.round)

      for streak in 0..<85 {
        let xAmount = hashNoise(streak, 11, 0x6A09_E667)
        let startAmount = hashNoise(streak, 29, 0xBB67_AE85)
        let lengthAmount = hashNoise(streak, 47, 0x3C6E_F372)
        let alphaAmount = hashNoise(streak, 71, 0xA54F_F53A)
        let x = CGFloat(10 + xAmount * 160)
        let startY = CGFloat(startAmount * 78)
        let endY = min(
          startY + CGFloat(118 + lengthAmount * 196),
          size.height - 8
        )
        let horizontalFade = sin(.pi * xAmount)
        let verticalFade = min(max((1 - startAmount) * 1.25, 0.2), 1)
        let streakAlpha = (0.018 + alphaAmount * 0.065)
          * horizontalFade * verticalFade
        graphics.setStrokeColor(UIColor(
          red: 0.36,
          green: 0.44,
          blue: 0.48,
          alpha: CGFloat(streakAlpha)
        ).cgColor)
        graphics.setLineWidth(CGFloat(0.35 + alphaAmount * 0.65))
        graphics.move(to: CGPoint(x: x, y: startY))
        graphics.addLine(to: CGPoint(x: x - 7, y: endY))
        graphics.strokePath()
      }
    }
  }

  static func hokkaidoWeatherFocus(
    frame: RegionalWeatherFrame,
    nowcast: RegionalJMANowcastObservation?
  ) -> WeatherFocus? {
    if let nowcast,
       nowcast.width > 1,
       nowcast.height > 1,
       nowcast.rainSignal.count == nowcast.width * nowcast.height {
      var bestSignal: Float = 0
      var bestCoordinate: CLLocationCoordinate2D?
      for row in 0..<nowcast.height {
        let latitude = nowcast.latitude(forRow: row)
        guard (40.5...46.7).contains(latitude) else { continue }
        for column in 0..<nowcast.width {
          let longitude = nowcast.longitude(forColumn: column)
          guard (138.5...147.5).contains(longitude) else { continue }
          let signal = nowcast.rainSignal[row * nowcast.width + column]
          if signal > bestSignal {
            bestSignal = signal
            bestCoordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
          }
        }
      }
      if let bestCoordinate, bestSignal > 0.01 {
        return WeatherFocus(
          coordinate: bestCoordinate,
          rainMMH: nowcastRainMMH(bestSignal),
          usesJMANowcast: true
        )
      }
    }

    guard frame.precipitationMMH.count == frame.width * frame.height else { return nil }
    var bestRain: Float = 0
    var bestCoordinate: CLLocationCoordinate2D?
    for row in 0..<frame.height {
      let latitude = frame.latitude(forRow: row)
      guard (40.5...46.7).contains(latitude) else { continue }
      for column in 0..<frame.width {
        let longitude = frame.longitude(forColumn: column)
        guard (138.5...147.5).contains(longitude) else { continue }
        let rain = max(frame.precipitationMMH[row * frame.width + column], 0)
        if rain > bestRain {
          bestRain = rain
          bestCoordinate = CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
        }
      }
    }
    guard let bestCoordinate else { return nil }
    return WeatherFocus(
      coordinate: bestCoordinate,
      rainMMH: bestRain,
      usesJMANowcast: false
    )
  }

  private static func effectiveRainMMH(
    frame: RegionalWeatherFrame,
    nowcast: RegionalJMANowcastObservation?,
    nowcastWeight: Float,
    expandsNowcastForCloud: Bool,
    latitude: Double,
    longitude: Double
  ) -> Float {
    let modelRain = max(frameSample(
      frame.precipitationMMH,
      frame: frame,
      latitude: latitude,
      longitude: longitude,
      normalizesPercent: false
    ), 0)
    let nowcastWeight = min(max(nowcastWeight, 0), 1)
    let signal = expandsNowcastForCloud
      ? nowcastCloudSupportSample(nowcast, latitude: latitude, longitude: longitude)
      : nowcastSample(nowcast, latitude: latitude, longitude: longitude)
    guard nowcastWeight > 0, let signal else {
      return modelRain
    }
    let observedRain = nowcastRainMMH(signal)
    return modelRain + (observedRain - modelRain) * nowcastWeight
  }

  private static func nowcastRainMMH(_ signal: Float) -> Float {
    pow(min(max(signal, 0), 1), 1.75) * 85
  }

  private static func nowcastCloudSupportSample(
    _ nowcast: RegionalJMANowcastObservation?,
    latitude: Double,
    longitude: Double
  ) -> Float? {
    guard let nowcast else { return nil }
    var best: Float?
    for latitudeOffset in [-nowcast.latitudeIncrement, 0, nowcast.latitudeIncrement] {
      for longitudeOffset in [-nowcast.longitudeIncrement, 0, nowcast.longitudeIncrement] {
        guard let sample = nowcastSample(
          nowcast,
          latitude: latitude + latitudeOffset,
          longitude: longitude + longitudeOffset
        ) else { continue }
        best = max(best ?? sample, sample)
      }
    }
    return best
  }

  private static func frameSample(
    _ values: [Float],
    frame: RegionalWeatherFrame,
    latitude: Double,
    longitude: Double,
    normalizesPercent: Bool
  ) -> Float {
    guard frame.width > 1,
          frame.height > 1,
          values.count == frame.width * frame.height else { return 0 }
    let latitudeDirection = frame.latitudeLast >= frame.latitudeFirst ? 1.0 : -1.0
    let longitudeDirection = frame.longitudeLast >= frame.longitudeFirst ? 1.0 : -1.0
    let row = (latitude - frame.latitudeFirst)
      / (latitudeDirection * max(frame.latitudeIncrement, 0.000_001))
    let column = (longitude - frame.longitudeFirst)
      / (longitudeDirection * max(frame.longitudeIncrement, 0.000_001))
    guard row >= 0,
          row <= Double(frame.height - 1),
          column >= 0,
          column <= Double(frame.width - 1) else { return 0 }
    let value = bilinearSample(
      values,
      width: frame.width,
      height: frame.height,
      row: row,
      column: column
    )
    return normalizesPercent && value > 1.5 ? value / 100 : value
  }

  private static func observationSample(
    _ observation: RegionalHimawariObservation?,
    latitude: Double,
    longitude: Double
  ) -> Float? {
    guard let observation,
          observation.width > 1,
          observation.height > 1,
          observation.cloudTopSignal.count == observation.width * observation.height else {
      return nil
    }
    let row = (observation.latitudeFirst - latitude)
      / max(observation.latitudeIncrement, 0.000_001)
    let column = (longitude - observation.longitudeFirst)
      / max(observation.longitudeIncrement, 0.000_001)
    guard row >= 0,
          row <= Double(observation.height - 1),
          column >= 0,
          column <= Double(observation.width - 1) else { return nil }
    return bilinearSample(
      observation.cloudTopSignal,
      width: observation.width,
      height: observation.height,
      row: row,
      column: column
    )
  }

  private static func nowcastSample(
    _ nowcast: RegionalJMANowcastObservation?,
    latitude: Double,
    longitude: Double
  ) -> Float? {
    guard let nowcast,
          nowcast.width > 1,
          nowcast.height > 1,
          nowcast.rainSignal.count == nowcast.width * nowcast.height else {
      return nil
    }
    let row = (nowcast.latitudeFirst - latitude)
      / max(nowcast.latitudeIncrement, 0.000_001)
    let column = (longitude - nowcast.longitudeFirst)
      / max(nowcast.longitudeIncrement, 0.000_001)
    guard row >= 0,
          row <= Double(nowcast.height - 1),
          column >= 0,
          column <= Double(nowcast.width - 1) else { return nil }
    return bilinearSample(
      nowcast.rainSignal,
      width: nowcast.width,
      height: nowcast.height,
      row: row,
      column: column
    )
  }

  private static func bilinearSample(
    _ values: [Float],
    width: Int,
    height: Int,
    row: Double,
    column: Double
  ) -> Float {
    let row0 = min(max(Int(floor(row)), 0), height - 1)
    let column0 = min(max(Int(floor(column)), 0), width - 1)
    let row1 = min(row0 + 1, height - 1)
    let column1 = min(column0 + 1, width - 1)
    let rowAmount = Float(min(max(row - Double(row0), 0), 1))
    let columnAmount = Float(min(max(column - Double(column0), 0), 1))
    let top = values[row0 * width + column0]
      + (values[row0 * width + column1] - values[row0 * width + column0]) * columnAmount
    let bottom = values[row1 * width + column0]
      + (values[row1 * width + column1] - values[row1 * width + column0]) * columnAmount
    return top + (bottom - top) * rowAmount
  }

  private static func smoothstep(_ low: Float, _ high: Float, _ value: Float) -> Float {
    let amount = min(max((value - low) / max(high - low, 0.000_001), 0), 1)
    return amount * amount * (3 - 2 * amount)
  }

  private static func fractalNoise(x: Float, y: Float, seed: UInt32) -> Float {
    var value: Float = 0
    var amplitude: Float = 0.56
    var normalization: Float = 0
    var frequency: Float = 1
    for octave in 0..<4 {
      value += valueNoise(
        x: x * frequency,
        y: y * frequency,
        seed: seed &+ UInt32(octave) &* 0x9E37_79B9
      ) * amplitude
      normalization += amplitude
      frequency *= 2.03
      amplitude *= 0.51
    }
    return value / max(normalization, 0.000_001)
  }

  private static func valueNoise(x: Float, y: Float, seed: UInt32) -> Float {
    let x0 = Int(floor(x))
    let y0 = Int(floor(y))
    let xAmount = smoothstep(0, 1, x - Float(x0))
    let yAmount = smoothstep(0, 1, y - Float(y0))
    let top = hashNoise(x0, y0, seed)
      + (hashNoise(x0 + 1, y0, seed) - hashNoise(x0, y0, seed)) * xAmount
    let bottom = hashNoise(x0, y0 + 1, seed)
      + (hashNoise(x0 + 1, y0 + 1, seed) - hashNoise(x0, y0 + 1, seed)) * xAmount
    return top + (bottom - top) * yAmount
  }

  private static func hashNoise(_ x: Int, _ y: Int, _ seed: UInt32) -> Float {
    var value = UInt32(truncatingIfNeeded: x &* 73_856_093)
    value ^= UInt32(truncatingIfNeeded: y &* 19_349_663)
    value ^= seed
    value = (value ^ (value >> 16)) &* 2_246_822_519
    value = (value ^ (value >> 13)) &* 3_266_489_917
    value ^= value >> 16
    return Float(value & 0x00FF_FFFF) / Float(0x0100_0000)
  }

  private static func random(_ row: Int, _ column: Int, _ salt: Int) -> Float {
    hashNoise(row, column, UInt32(truncatingIfNeeded: salt &* 83_492_791))
  }

  private static func writePremultipliedPixel(
    red: Float,
    green: Float,
    blue: Float,
    alpha: Float,
    into pixels: inout [UInt8],
    at offset: Int
  ) {
    let alpha = min(max(alpha, 0), 1)
    pixels[offset] = UInt8((min(max(red, 0), 1) * alpha * 255).rounded())
    pixels[offset + 1] = UInt8((min(max(green, 0), 1) * alpha * 255).rounded())
    pixels[offset + 2] = UInt8((min(max(blue, 0), 1) * alpha * 255).rounded())
    pixels[offset + 3] = UInt8((alpha * 255).rounded())
  }

  private static func makeImage(
    pixels: [UInt8],
    width: Int,
    height: Int,
    hasContent: Bool
  ) -> UIImage? {
    guard hasContent,
          let provider = CGDataProvider(data: Data(pixels) as CFData),
          let image = CGImage(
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
          ) else { return nil }
    return UIImage(cgImage: image)
  }
}

/// Reference-owned ArcGIS resources for one presentation.
///
/// SwiftUI recreates the surrounding `View` value whenever camera state
/// changes. Keeping Scene, ImageFrame and the generated canopy here ensures
/// those expensive resources are constructed once for the lifetime of the
/// full-screen presentation rather than once per camera callback.
private final class Regional3DArcGISPreparedScene: ObservableObject {
  let scene: ArcGIS.Scene
  let cameraController: CameraController
  let demoOrbitCameraController: OrbitLocationCameraController?
  let initialCamera: Camera
  let nativeWeatherOverlays: [ImageOverlay]
  /// The PNG, world file and WGS84 projection file must outlive ImageFrame.
  let nativeCloudImageURLs: [URL]
  let nativeWeatherGraphicsOverlays: [GraphicsOverlay]
  let compositeCameraState: Regional3DCompositeCameraState
  let hokkaidoWeatherFocus: Regional3DArcGISWeatherOverlayRenderer.WeatherFocus?

  init(
    target: Regional3DAppleMapTarget,
    frame: RegionalWeatherFrame,
    observation: RegionalHimawariObservation?,
    nowcast: RegionalJMANowcastObservation?,
    showsClouds: Bool,
    showsPrecipitation: Bool,
    nowcastObservationWeight: Float,
    isDemoWeather: Bool,
    cameraController: CameraController,
    demoOrbitCameraController: OrbitLocationCameraController?,
    initialCamera: Camera
  ) {
    hokkaidoWeatherFocus = Regional3DArcGISWeatherOverlayRenderer.hokkaidoWeatherFocus(
      frame: frame,
      nowcast: nowcast
    )

    let imageryURL = URL(
      string: "https://services.arcgisonline.com/ArcGIS/rest/services/World_Imagery/MapServer"
    )!
    let elevationURL = URL(
      string: "https://elevation3d.arcgis.com/arcgis/rest/services/WorldElevation3D/Terrain3D/ImageServer"
    )!
    let imagery = ArcGISTiledLayer(url: imageryURL)
    let scene = ArcGIS.Scene(basemapStyle: .arcGISImageryStandard)
    scene.basemap = Basemap(baseLayer: imagery)
    scene.baseSurface.addElevationSource(ArcGISTiledElevationSource(url: elevationURL))
    scene.baseSurface.elevationExaggeration = 1.15
    // The public scene keeps ArcGIS's terrain collision guard. The explicitly
    // labelled synthetic flight, however, follows a fixed offshore camera
    // path close to cloud base. `stayAbove` repeatedly rewrote that camera to
    // pitch 1 degree and several kilometres higher while elevation tiles were
    // refining, which looked like both the map and cloud field had jumped.
    scene.baseSurface.navigationConstraint = isDemoWeather
      ? .unconstrained
      : .stayAbove

    let camera = initialCamera
    scene.initialViewpoint = Viewpoint(boundingGeometry: camera.location, camera: camera)

#if DEBUG
    let disablesNativeCloudImage = ProcessInfo.processInfo.arguments.contains(
      "--arcgis-image-overlay-disabled"
    )
    let nativeCloudImage = disablesNativeCloudImage
      ? nil
      : Regional3DArcGISWeatherOverlayRenderer.makeImages(
        frame: frame,
        observation: observation,
        nowcast: nowcast,
        observationWeight: nowcastObservationWeight,
        showsClouds: showsClouds,
        // JMA rain supports the white cloud canopy; no coloured radar image
        // is attached to the ArcGIS scene.
        showsPrecipitation: showsPrecipitation
      ).clouds
#else
    let nativeCloudImage = Regional3DArcGISWeatherOverlayRenderer.makeImages(
      frame: frame,
      observation: observation,
      nowcast: nowcast,
      observationWeight: nowcastObservationWeight,
      showsClouds: showsClouds,
      showsPrecipitation: showsPrecipitation
    ).clouds
#endif
    var nativeWeatherOverlays: [ImageOverlay] = []
    var nativeCloudImageURLs: [URL] = []
    if let nativeCloudImage {
#if DEBUG
      print(String(
        format: "ArcGIS native canopy image %.0fx%.0f scale %.1f",
        nativeCloudImage.size.width,
        nativeCloudImage.size.height,
        nativeCloudImage.scale
      ))
      if ProcessInfo.processInfo.arguments.contains("--arcgis-hokkaido-test"),
         let pngData = nativeCloudImage.pngData() {
        let previewURL = FileManager.default.temporaryDirectory
          .appendingPathComponent("arcgis-native-canopy-preview.png")
        do {
          try pngData.write(to: previewURL, options: .atomic)
          print("ArcGIS native canopy preview: \(previewURL.path)")
        } catch {
          print("ArcGIS native canopy preview write failed: \(error)")
        }
      }
#endif
      let nativeFiles = Self.makeGeoreferencedCanopyFiles(image: nativeCloudImage)
      nativeCloudImageURLs = nativeFiles.urls
      if let imageURL = nativeFiles.imageURL {
        // ImageFrame's URL initializer is the ArcGIS 200.8 API that officially
        // consumes an adjacent world file on iOS.
        let cloudOverlay = ImageOverlay()
        cloudOverlay.imageFrame = ImageFrame(url: imageURL)
        cloudOverlay.opacity = 0.90
        nativeWeatherOverlays = [cloudOverlay]
      }
#if DEBUG
      print("ArcGIS native georeferenced canopy: \(!nativeWeatherOverlays.isEmpty)")
#endif
    }
    // Near-view rain belongs to the Metal pass. ArcGIS receives no screen-
    // sized billboard curtains, which previously accumulated at the horizon.
    let nativeWeatherGraphicsOverlays: [GraphicsOverlay] = []
    Regional3DArcGISSceneView.applyWeatherLOD(
      to: nativeWeatherGraphicsOverlays,
      imageOverlays: nativeWeatherOverlays,
      altitude: camera.location.z ?? 0,
      pitch: camera.pitch,
      isVisible: true,
      isDemoWeather: isDemoWeather
    )
    let compositeCameraState = Regional3DCompositeCameraState()
    Regional3DArcGISSceneView.publishCompositeCamera(
      camera,
      horizontalFieldOfView: 55,
      prefersResponsiveUpdates: false,
      to: compositeCameraState
    )

    self.scene = scene
    self.cameraController = cameraController
    self.demoOrbitCameraController = demoOrbitCameraController
    self.initialCamera = initialCamera
    self.nativeWeatherOverlays = nativeWeatherOverlays
    self.nativeCloudImageURLs = nativeCloudImageURLs
    self.nativeWeatherGraphicsOverlays = nativeWeatherGraphicsOverlays
    self.compositeCameraState = compositeCameraState
  }

  deinit {
    for url in nativeCloudImageURLs {
      try? FileManager.default.removeItem(at: url)
    }
  }

  private static func makeGeoreferencedCanopyFiles(
    image: UIImage
  ) -> (imageURL: URL?, urls: [URL]) {
    guard let pngData = image.pngData(),
          image.size.width > 0,
          image.size.height > 0 else { return (nil, []) }

    let fileBase = "extremeweather-arcgis-canopy-\(UUID().uuidString)"
    let temporaryDirectory = FileManager.default.temporaryDirectory
    let imageURL = temporaryDirectory.appendingPathComponent(fileBase + ".png")
    // ArcGIS documents both world-file naming conventions. Runtime 200.8
    // recognises the full image suffix plus "w" (`.pngw`) on iOS, while GIS
    // desktop tools commonly use the abbreviated `.pgw`; write both.
    let worldURL = temporaryDirectory.appendingPathComponent(fileBase + ".pngw")
    let alternateWorldURL = temporaryDirectory.appendingPathComponent(fileBase + ".pgw")
    let projectionURL = temporaryDirectory.appendingPathComponent(fileBase + ".prj")
    let longitudePerPixel = (
      Regional3DMapDomain.eastLongitude - Regional3DMapDomain.westLongitude
    ) / Double(image.size.width)
    let latitudePerPixel = (
      Regional3DMapDomain.northLatitude - Regional3DMapDomain.southLatitude
    ) / Double(image.size.height)
    let firstPixelLongitude = Regional3DMapDomain.westLongitude
      + longitudePerPixel * 0.5
    // The PNG now stores the meteorological grid north-first, so its first
    // pixel is the upper-left cell and the world-file Y scale is negative.
    let firstPixelLatitude = Regional3DMapDomain.northLatitude
      - latitudePerPixel * 0.5
    func decimal(_ value: Double) -> String {
      String(
        format: "%.15f",
        locale: Locale(identifier: "en_US_POSIX"),
        value
      )
    }
    let worldFile = [
      decimal(longitudePerPixel),
      "0.0",
      "0.0",
      decimal(-latitudePerPixel),
      decimal(firstPixelLongitude),
      decimal(firstPixelLatitude),
    ].joined(separator: "\n") + "\n"
    let projection = """
      GEOGCS["GCS_WGS_1984",DATUM["D_WGS_1984",SPHEROID["WGS_1984",6378137.0,298.257223563]],PRIMEM["Greenwich",0.0],UNIT["Degree",0.0174532925199433]]
      """
    do {
      try pngData.write(to: imageURL, options: .atomic)
      try Data(worldFile.utf8).write(to: worldURL, options: .atomic)
      try Data(worldFile.utf8).write(to: alternateWorldURL, options: .atomic)
      try Data(projection.utf8).write(to: projectionURL, options: .atomic)
      return (
        imageURL,
        [imageURL, worldURL, alternateWorldURL, projectionURL]
      )
    } catch {
#if DEBUG
      print("ArcGIS georeferenced canopy write failed: \(error)")
#endif
      for url in [imageURL, worldURL, alternateWorldURL, projectionURL] {
        try? FileManager.default.removeItem(at: url)
      }
      return (nil, [])
    }
  }
}

/// Experimental high-altitude scene that keeps ArcGIS terrain navigation and
/// ExtremeWeather's existing weather volume independent. The separation lets
/// the public build disable ArcGIS without changing the Apple/Metal fallback.
struct Regional3DArcGISSceneView: View {
  let target: Regional3DAppleMapTarget
  let frame: RegionalWeatherFrame
  let cycloneFocus: RegionalTropicalCycloneCandidate?
  let observation: RegionalHimawariObservation?
  let nowcast: RegionalJMANowcastObservation?
  let quality: Regional3DRenderQuality
  let showsClouds: Bool
  let showsPrecipitation: Bool
  let nowcastObservationWeight: Float
  let isDemoWeather: Bool
  let usesBuildWeekStormVolume: Bool
  let demoTitle: String?
  private let presentationSunDate: Date

  @Environment(\.dismiss) private var dismiss
  @StateObject private var preparedScene: Regional3DArcGISPreparedScene
  @State private var weatherIsVisible = true
  @State private var sceneErrorText: String?
  @State private var currentAltitude: Double
  @State private var currentPitch: Double
  @State private var raymarchedWeatherOpacity: Double
  @State private var cameraIsMoving = false
  @State private var sceneIsReady = false
  @State private var cameraSettleTask: Task<Void, Never>?
  @State private var cloudTourTask: Task<Void, Never>?
  @State private var sceneProxy: SceneViewProxy?
  @State private var cameraRecenterToken = 0
  @State private var cloudTourIsRunning = false

  private var scene: ArcGIS.Scene { preparedScene.scene }
  private var cameraController: CameraController { preparedScene.cameraController }
  private var demoOrbitCameraController: OrbitLocationCameraController? {
    preparedScene.demoOrbitCameraController
  }
  private var nativeWeatherOverlays: [ImageOverlay] {
    preparedScene.nativeWeatherOverlays
  }
  private var nativeWeatherGraphicsOverlays: [GraphicsOverlay] {
    preparedScene.nativeWeatherGraphicsOverlays
  }
  private var compositeCameraState: Regional3DCompositeCameraState {
    preparedScene.compositeCameraState
  }
  private var hokkaidoWeatherFocus: Regional3DArcGISWeatherOverlayRenderer.WeatherFocus? {
    preparedScene.hokkaidoWeatherFocus
  }

  init(
    target: Regional3DAppleMapTarget,
    frame: RegionalWeatherFrame,
    cycloneFocus: RegionalTropicalCycloneCandidate?,
    observation: RegionalHimawariObservation?,
    nowcast: RegionalJMANowcastObservation?,
    quality: Regional3DRenderQuality,
    showsClouds: Bool,
    showsPrecipitation: Bool,
    nowcastObservationWeight: Float,
    isDemoWeather: Bool,
    usesBuildWeekStormVolume: Bool,
    demoTitle: String?
  ) {
    self.target = target
    self.frame = frame
    self.cycloneFocus = cycloneFocus
    self.observation = observation
    self.nowcast = nowcast
    self.quality = quality
    self.showsClouds = showsClouds
    self.showsPrecipitation = showsPrecipitation
    self.nowcastObservationWeight = nowcastObservationWeight
    self.isDemoWeather = isDemoWeather
    self.usesBuildWeekStormVolume = usesBuildWeekStormVolume
    self.demoTitle = demoTitle
    self.presentationSunDate = Self.presentationDaylightDate(for: frame.validTime)
    let altitude = min(max(target.distance * 1.8, 14_000), 90_000)
    let initialCamera: Camera
    let sceneCameraController: CameraController
    let demoOrbitCameraController: OrbitLocationCameraController?
    if isDemoWeather, let cycloneFocus {
      let stormLatitude = usesBuildWeekStormVolume ? 37.70 : cycloneFocus.latitude
      let stormLongitude = usesBuildWeekStormVolume ? 137.30 : cycloneFocus.longitude
      let stormTarget = Point(
        x: stormLongitude,
        y: stormLatitude,
        z: 5_200,
        spatialReference: .wgs84
      )
      initialCamera = Camera(
        lookingAt: stormTarget,
        // Open inside the volume handoff range. The former 680 km start
        // showed only terrain for several pinch gestures, so a correctly
        // working storm still looked absent on first presentation.
        distance: 180_000,
        heading: 225,
        pitch: 54,
        roll: 0
      )
      // A location-orbit controller intentionally forbids moving the focal
      // point. That made the public demo feel frozen: users could pinch and
      // rotate, but a one-finger drag could never explore another region.
      // Keep it only for the deterministic Simulator fly-in. Interactive
      // builds use the standard globe controller and expose an explicit
      // "return to storm" action if the user navigates away.
#if DEBUG
      if ProcessInfo.processInfo.arguments.contains("--arcgis-buildweek-storm-demo") {
        let orbitController = OrbitLocationCameraController(
          target: stormTarget,
          distance: 680_000
        )
        orbitController.cameraHeadingOffset = 225
        orbitController.cameraPitchOffset = 54
        orbitController.minCameraDistance = 7_500
        orbitController.maxCameraDistance = 1_450_000
        orbitController.minCameraPitchOffset = 28
        orbitController.maxCameraPitchOffset = 82
        orbitController.cameraDistanceIsInteractive = true
        orbitController.cameraHeadingOffsetIsInteractive = true
        orbitController.cameraPitchOffsetIsInteractive = true
        sceneCameraController = orbitController
        demoOrbitCameraController = orbitController
      } else {
        sceneCameraController = GlobeCameraController()
        demoOrbitCameraController = nil
      }
#else
      sceneCameraController = GlobeCameraController()
      demoOrbitCameraController = nil
#endif
    } else {
      initialCamera = Camera(
        latitude: target.coordinate.latitude,
        longitude: target.coordinate.longitude,
        altitude: altitude,
        heading: target.heading,
        pitch: Double(target.pitch),
        roll: 0
      )
      sceneCameraController = GlobeCameraController()
      demoOrbitCameraController = nil
    }
    let initialAltitude = initialCamera.location.z ?? altitude
    _preparedScene = StateObject(wrappedValue: Regional3DArcGISPreparedScene(
      target: target,
      frame: frame,
      observation: observation,
      nowcast: nowcast,
      showsClouds: showsClouds,
      showsPrecipitation: showsPrecipitation,
      nowcastObservationWeight: nowcastObservationWeight,
      isDemoWeather: isDemoWeather,
      cameraController: sceneCameraController,
      demoOrbitCameraController: demoOrbitCameraController,
      initialCamera: initialCamera
    ))
    let initialLOD = Self.weatherLOD(
      altitude: initialAltitude,
      pitch: initialCamera.pitch,
      isDemoWeather: isDemoWeather
    )
    _currentAltitude = State(initialValue: initialAltitude)
    _currentPitch = State(initialValue: initialCamera.pitch)
    _raymarchedWeatherOpacity = State(initialValue: Double(initialLOD.volume))
  }

  var body: some View {
    ZStack(alignment: .top) {
      SceneViewReader { proxy in
        SceneView(
          scene: scene,
          cameraController: cameraController,
          graphicsOverlays: nativeWeatherGraphicsOverlays,
          imageOverlays: nativeWeatherOverlays
        )
          // ArcGIS's momentum can keep translating a high-altitude globe long
          // after the finger is released. It looked like an unexplained warp
          // and could leave the synthetic storm thousands of kilometres away.
          // Direct drag, rotate, tilt and pinch navigation remain available.
          .flickingDisabled(true)
          .atmosphereEffect(.realistic)
          .sunLighting(.light)
          // ArcGIS's terrain imagery is captured in daylight, and the Metal
          // weather pass also uses an editorial daylight key. Keeping the
          // scene at the observation's 02:00 local sun position produced a
          // black star field behind a daytime basemap and flattened every
          // cloud shadow. Data/UI timestamps remain the real valid time; only
          // presentation lighting is shifted to local early afternoon.
          .sunDate(presentationSunDate)
          .onDrawStatusChanged { drawStatus in
            // The Metal pass can finish before ArcGIS has drawn its first
            // imagery/elevation frame. Showing an opaque tower over ArcGIS's
            // temporary white surface looked like a cloud pop even though the
            // weather state itself had not changed. Once the first complete
            // frame arrives, keep the atmosphere enabled during later tile
            // refinements and camera gestures.
            if drawStatus == .completed {
              sceneIsReady = true
            }
          }
          .onCameraChanged { camera in
            let altitude = camera.location.z ?? 0
            let pitch = camera.pitch
            currentAltitude = altitude
            currentPitch = pitch
            cameraIsMoving = true
            cameraSettleTask?.cancel()
            Self.publishCompositeCamera(
              camera,
              horizontalFieldOfView: proxy.fieldOfView,
              prefersResponsiveUpdates: true,
              to: compositeCameraState
            )
            let lod = Self.weatherLOD(
              altitude: altitude,
              pitch: pitch,
              isDemoWeather: isDemoWeather
            )
            raymarchedWeatherOpacity = weatherIsVisible ? Double(lod.volume) : 0
            Self.applyWeatherLOD(
              to: nativeWeatherGraphicsOverlays,
              imageOverlays: nativeWeatherOverlays,
              altitude: altitude,
              pitch: pitch,
              isVisible: weatherIsVisible,
              isDemoWeather: isDemoWeather,
              response: 0.22
            )
            let settledCamera = camera
            let settledFieldOfView = proxy.fieldOfView
            cameraSettleTask = Task { @MainActor in
              try? await Task.sleep(for: .milliseconds(280))
              guard !Task.isCancelled else { return }
              cameraIsMoving = false
              Self.publishCompositeCamera(
                settledCamera,
                horizontalFieldOfView: settledFieldOfView,
                prefersResponsiveUpdates: false,
                to: compositeCameraState
              )
              let settledAltitude = settledCamera.location.z ?? 0
              let settledPitch = settledCamera.pitch
#if DEBUG
              if isDemoWeather,
                 ProcessInfo.processInfo.arguments.contains("--arcgis-buildweek-storm-demo") {
                print(String(
                  format: "ArcGIS demo camera lat %.5f lon %.5f alt %.0f heading %.2f pitch %.2f orbit %.0f",
                  settledCamera.location.y,
                  settledCamera.location.x,
                  settledAltitude,
                  settledCamera.heading,
                  settledPitch,
                  demoOrbitCameraController?.cameraDistance ?? -1
                ))
              }
#endif
              let settledLOD = Self.weatherLOD(
                altitude: settledAltitude,
                pitch: settledPitch,
                isDemoWeather: isDemoWeather
              )
              raymarchedWeatherOpacity = weatherIsVisible
                ? Double(settledLOD.volume)
                : 0
              Self.applyWeatherLOD(
                to: nativeWeatherGraphicsOverlays,
                imageOverlays: nativeWeatherOverlays,
                altitude: settledAltitude,
                pitch: settledPitch,
                isVisible: weatherIsVisible,
                isDemoWeather: isDemoWeather,
                response: 0.72
              )
            }
          }
          .task {
            do {
              for overlay in nativeWeatherOverlays {
                guard let frame = overlay.imageFrame else { continue }
                do {
                  try await frame.load()
                } catch {
#if DEBUG
                  print("ArcGIS georeferenced ImageFrame load failed: \(error)")
#endif
                  sceneErrorText = "雲画像を読み込めませんでした: \(error.localizedDescription)"
                }
              }
#if DEBUG
              print(
                "ArcGIS canopy ImageFrame extent: \(String(describing: nativeWeatherOverlays.first?.imageFrame?.extent))"
              )
#endif
              try await scene.load()
              // Streaming imagery/elevation can keep DrawStatus in progress
              // even after the first usable terrain frame is on screen. The
              // draw-status callback remains the fastest path, but do not let
              // the Metal atmosphere stay permanently hidden on a slow or
              // continuously refining ArcGIS scene.
              if !sceneIsReady {
                try? await Task.sleep(for: .milliseconds(650))
                sceneIsReady = true
              }
#if DEBUG
              print(
                "ArcGIS scene spatial reference: \(String(describing: scene.spatialReference?.wkid))"
              )
#endif
#if DEBUG
              let arguments = ProcessInfo.processInfo.arguments
              if arguments.contains("--arcgis-buildweek-canopy-test") {
                proxy.setViewpointCamera(Camera(
                  latitude: 37.70,
                  longitude: 137.30,
                  altitude: 4_200_000,
                  heading: 0,
                  pitch: 10,
                  roll: 0
                ))
              } else if arguments.contains("--arcgis-buildweek-cloud-tour-test") {
                try? await Task.sleep(for: .seconds(1.6))
                guard !cloudTourIsRunning else { return }
                cloudTourIsRunning = true
                await runBuildWeekCloudTour(using: proxy)
              } else if arguments.contains("--arcgis-buildweek-storm-demo") {
                try? await Task.sleep(for: .seconds(4.0))
                let approaches: [(distance: Double, pitch: Double)] = [
                  (430_000, 58),
                  (260_000, 64),
                  (150_000, 69),
                  (95_000, 72),
                  (65_000, 74),
                ]
                if let demoOrbitCameraController {
                  for approach in approaches {
                    _ = await demoOrbitCameraController.moveCamera(
                      distanceDelta: approach.distance
                        - demoOrbitCameraController.cameraDistance,
                      headingDelta: 0,
                      pitchDelta: approach.pitch
                        - demoOrbitCameraController.cameraPitchOffset,
                      duration: 2.8
                    )
                  }
                }
              } else if arguments.contains("--arcgis-orbit-test") {
                proxy.setViewpointCamera(Camera(
                  latitude: target.coordinate.latitude,
                  longitude: target.coordinate.longitude,
                  altitude: 2_400_000,
                  heading: target.heading,
                  pitch: 38,
                  roll: 0
                ))
              } else if arguments.contains("--arcgis-flight-test") {
                proxy.setViewpointCamera(Camera(
                  latitude: 34.0,
                  longitude: 132.0,
                  altitude: 18_000,
                  heading: 245,
                  pitch: 62,
                  roll: 0
                ))
              } else if arguments.contains("--arcgis-hokkaido-test")
                || arguments.contains("--arcgis-hokkaido-flight-test")
                || arguments.contains("--arcgis-hokkaido-cloud-test")
                || arguments.contains("--arcgis-hokkaido-animation-test") {
                let focus = hokkaidoWeatherFocus?.coordinate
                  ?? CLLocationCoordinate2D(latitude: 43.4, longitude: 142.6)
                // Reproduce the altitude/pitch pairs from the latest physical
                // iPhone recording while keeping the strongest live JMA cell
                // centered. A single long ArcGIS interpolation between
                // Camera(lookingAt:) values can take a curved path and briefly
                // increase altitude. Drive short focus-locked increments here
                // instead, matching the simulator interaction budget.
                func testCamera(altitude: Double, pitch: Double) -> Camera {
                  let targetAltitude = 3_200.0
                  let pitchRadians = pitch * .pi / 180
                  let lineOfSightDistance = max(altitude - targetAltitude, 1_000)
                    / max(cos(pitchRadians), 0.02)
                  return Camera(
                    lookingAt: Point(
                      x: focus.longitude,
                      y: focus.latitude,
                      z: targetAltitude,
                      spatialReference: .wgs84
                    ),
                    distance: lineOfSightDistance,
                    heading: 218,
                    pitch: pitch,
                    roll: 0
                  )
                }
                @MainActor func animateTestCamera(
                  fromAltitude: Double,
                  fromPitch: Double,
                  toAltitude: Double,
                  toPitch: Double,
                  duration: Double
                ) async {
                  // A handful of close, focus-locked segments prevents the
                  // long curved ArcGIS path without forcing SceneView to
                  // rebuild terrain for every display frame.
                  let stepCount = 3
                  for step in 1...stepCount {
                    let linearAmount = Double(step) / Double(stepCount)
                    let amount = linearAmount * linearAmount * (3 - 2 * linearAmount)
                    let altitude = fromAltitude + (toAltitude - fromAltitude) * amount
                    let pitch = fromPitch + (toPitch - fromPitch) * amount
                    _ = await proxy.setViewpointCamera(
                      testCamera(altitude: altitude, pitch: pitch),
                      duration: duration / Double(stepCount)
                    )
                  }
                }
                let regionalCamera = testCamera(altitude: 245_000, pitch: 68)
                let flightCamera = testCamera(altitude: 70_000, pitch: 70)
                let cloudCamera = testCamera(
                  altitude: arguments.contains("--regional3d-density-debug") ? 28_000 : 38_000,
                  pitch: 76
                )
                let cloudInteriorCamera = Camera(
                  latitude: focus.latitude,
                  longitude: focus.longitude,
                  altitude: 7_000,
                  heading: 218,
                  pitch: 88,
                  roll: 0
                )
                let canopyInspectionCamera = Camera(
                  latitude: focus.latitude,
                  longitude: focus.longitude,
                  altitude: 245_000,
                  heading: 0,
                  pitch: 0,
                  roll: 0
                )
                if arguments.contains("--arcgis-hokkaido-cloud-test") {
                  proxy.setViewpointCamera(cloudCamera)
                } else if arguments.contains("--arcgis-hokkaido-flight-test") {
                  proxy.setViewpointCamera(flightCamera)
                } else if arguments.contains("--arcgis-hokkaido-animation-test") {
                  proxy.setViewpointCamera(regionalCamera)
                  try? await Task.sleep(for: .seconds(5.0))
                  await animateTestCamera(
                    fromAltitude: 245_000,
                    fromPitch: 68,
                    toAltitude: 100_000,
                    toPitch: 80,
                    duration: 3.5
                  )
                  await animateTestCamera(
                    fromAltitude: 100_000,
                    fromPitch: 80,
                    toAltitude: 70_000,
                    toPitch: 70,
                    duration: 4.5
                  )
                  await animateTestCamera(
                    fromAltitude: 70_000,
                    fromPitch: 70,
                    toAltitude: 56_000,
                    toPitch: 55,
                    duration: 4.0
                  )
                  await animateTestCamera(
                    fromAltitude: 56_000,
                    fromPitch: 55,
                    toAltitude: 38_000,
                    toPitch: 76,
                    duration: 4.0
                  )
                  await animateTestCamera(
                    fromAltitude: 38_000,
                    fromPitch: 76,
                    toAltitude: 7_000,
                    toPitch: 88,
                    duration: 4.0
                  )
                  proxy.setViewpointCamera(cloudInteriorCamera)
                } else {
                  proxy.setViewpointCamera(canopyInspectionCamera)
                }
                if let focus = hokkaidoWeatherFocus {
                  print(String(
                    format: "ArcGIS Hokkaido focus %.3f, %.3f rain %.1f mm/h source %@",
                    focus.coordinate.latitude,
                    focus.coordinate.longitude,
                    focus.rainMMH,
                    focus.usesJMANowcast ? "JMA" : "GFS"
                  ))
                }
              }
#endif
            } catch {
              sceneErrorText = error.localizedDescription
            }
          }
          .task(id: cameraRecenterToken) {
            guard cameraRecenterToken > 0 else { return }
            _ = await proxy.setViewpointCamera(
              usesBuildWeekStormVolume
                ? buildWeekRegionalOverviewCamera
                : preparedScene.initialCamera,
              duration: 0.85
            )
          }
          .onAppear {
            // Keep the proxy outside SceneView's task lifetime. Camera
            // callbacks can rebuild the ArcGIS wrapper during a flight, but
            // the button-owned route must continue until completion.
            sceneProxy = proxy
          }
          .ignoresSafeArea()
      }

      Regional3DMetalAtmosphereOverlay(
        frame: frame,
        cycloneFocus: volumeCycloneFocus,
        observation: observation,
        nowcast: nowcast,
        quality: quality,
        showsClouds: showsClouds && weatherIsVisible && sceneIsReady,
        showsObservation: observation != nil,
        // The same JMA field drives both convective cloud growth and falling
        // streaks, avoiding a second screen-space billboard representation.
        showsPrecipitation: precipitationIsVisible && sceneIsReady,
        cameraMode: .flight,
        // The synthetic tower is already composed from vertically separated
        // cauliflower cells. Applying the 3x schematic scale stretched each
        // individual cell into a smoke column. Keep ArcGIS in physical height
        // so the cluster tops out near a plausible 14 km while retaining its
        // full parallax and fly-through density.
        verticalScale: .actual,
        nowcastObservationWeight: nowcastObservationWeight,
        usesBuildWeekStormVolume: usesBuildWeekStormVolume,
        interactionIsActive: cameraIsMoving,
        compositeCameraState: compositeCameraState
      )
      .ignoresSafeArea()
      .allowsHitTesting(false)
      .accessibilityHidden(true)
      .opacity(sceneIsReady ? raymarchedWeatherOpacity : 0)
      .animation(.easeOut(duration: 0.24), value: raymarchedWeatherOpacity)

      header
    }
    .onDisappear {
      cameraSettleTask?.cancel()
      cameraSettleTask = nil
      cloudTourTask?.cancel()
      cloudTourTask = nil
      sceneProxy = nil
    }
  }

  private var header: some View {
    VStack(spacing: 10) {
      HStack(spacing: 12) {
        Button {
          dismiss()
        } label: {
          Image(systemName: "xmark")
            .font(.title2.weight(.bold))
            .frame(width: 52, height: 52)
            .background(.black.opacity(0.72), in: Circle())
            .foregroundStyle(.white)
        }
        .accessibilityLabel("ArcGIS 3Dを閉じる")

        VStack(alignment: .leading, spacing: 2) {
          Text(isDemoWeather ? "ArcGIS 3D 荒天デモ" : "ArcGIS 3D（試験）")
            .font(.headline.weight(.bold))
            .foregroundStyle(isDemoWeather ? Color.orange : Color.primary)
          Text(headerSubtitle)
            .font(.caption)
            .lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(.ultraThinMaterial, in: Capsule())

        Spacer(minLength: 0)

        Button {
          weatherIsVisible.toggle()
          let lod = Self.weatherLOD(
            altitude: currentAltitude,
            pitch: currentPitch,
            isDemoWeather: isDemoWeather
          )
          raymarchedWeatherOpacity = weatherIsVisible ? Double(lod.volume) : 0
          Self.applyWeatherLOD(
            to: nativeWeatherGraphicsOverlays,
            imageOverlays: nativeWeatherOverlays,
            altitude: currentAltitude,
            pitch: currentPitch,
            isVisible: weatherIsVisible,
            isDemoWeather: isDemoWeather
          )
        } label: {
          Label(
            weatherIsVisible ? "気象 ON" : "気象 OFF",
            systemImage: weatherIsVisible ? "cloud.fill" : "cloud.slash"
          )
          .font(.caption.weight(.semibold))
          .padding(.horizontal, 12)
          .frame(height: 44)
          .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
        }
        .foregroundStyle(.primary)
      }

      HStack(spacing: 8) {
        Label("ArcGIS 200.8.2", systemImage: "globe.asia.australia.fill")
        Spacer()
        Text("高度 \(Self.altitudeText(currentAltitude))")
        Text("傾斜 \(Int(currentPitch.rounded()))°")
      }
      .font(.caption2.monospacedDigit().weight(.semibold))
      .padding(.horizontal, 14)
      .frame(height: 34)
      .background(.black.opacity(0.68), in: Capsule())
      .foregroundStyle(.white)

      if isDemoWeather {
        HStack(spacing: 8) {
          Button {
            cameraRecenterToken &+= 1
          } label: {
            Label("広域へ", systemImage: "globe.asia.australia.fill")
          }
          Button {
            guard !cloudTourIsRunning, let sceneProxy else { return }
            cloudTourIsRunning = true
            cloudTourTask?.cancel()
            // A button-owned unstructured task is intentionally independent
            // of SceneView's redraw lifetime. The outer onDisappear remains
            // the single cancellation owner.
            cloudTourTask = Task { @MainActor in
              await runBuildWeekCloudTour(using: sceneProxy)
            }
          } label: {
            Label(
              cloudTourIsRunning ? "雲中飛行中" : "雲中飛行",
              systemImage: cloudTourIsRunning ? "airplane.circle.fill" : "airplane"
            )
          }
          .disabled(cloudTourIsRunning)
          Spacer(minLength: 0)
              Text("約29秒の固定デモ")
            .foregroundStyle(.white.opacity(0.78))
        }
        .font(.caption2.weight(.semibold))
        .padding(.horizontal, 14)
        .frame(height: 34)
        .background(.black.opacity(0.68), in: Capsule())
        .foregroundStyle(.white)

        Label("MODELED / SYNTHETIC  ·  実際の実況・予報ではありません", systemImage: "exclamationmark.triangle.fill")
          .font(.caption2.weight(.bold))
          .padding(.horizontal, 12)
          .frame(height: 32)
          .background(.orange.opacity(0.92), in: Capsule())
          .foregroundStyle(.black)
          .accessibilityLabel("合成気象デモです。実際の実況や予報ではありません")
      }

      if let sceneErrorText {
        Text(sceneErrorText)
          .font(.caption2)
          .padding(.horizontal, 12)
          .padding(.vertical, 8)
          .background(.red.opacity(0.82), in: Capsule())
          .foregroundStyle(.white)
      }
    }
    .padding(.horizontal, 16)
    .padding(.top, 8)
  }

  private var headerSubtitle: String {
    if isDemoWeather {
      return "\(demoTitle ?? "荒天ショーケース") · 自由移動"
    }
#if DEBUG
    let arguments = ProcessInfo.processInfo.arguments
    if arguments.contains("--arcgis-hokkaido-test")
      || arguments.contains("--arcgis-hokkaido-flight-test")
      || arguments.contains("--arcgis-hokkaido-cloud-test")
      || arguments.contains("--arcgis-hokkaido-animation-test") {
      guard let focus = hokkaidoWeatherFocus else { return "北海道 気象接近テスト" }
      return String(
        format: "北海道 %@ %.1f mm/h",
        focus.usesJMANowcast ? "JMA実況" : "GFS",
        focus.rainMMH
      )
    }
#endif
    return target.title
  }

  @MainActor
  private func runBuildWeekCloudTour(using proxy: SceneViewProxy) async {
    let waypoints = buildWeekCloudTour
    defer {
      cloudTourIsRunning = false
      cloudTourTask = nil
    }
    guard let firstWaypoint = waypoints.first else { return }
    // Never ask ArcGIS to interpolate from the 180 km presentation overview
    // to a 900 m near-horizontal flight camera. Place the aircraft at the
    // offshore start, then interpolate only neighbouring geographic cameras.
    await proxy.setViewpointCamera(firstWaypoint.camera)
    try? await Task.sleep(for: .seconds(firstWaypoint.duration))
    var previousCamera = firstWaypoint.camera
    for waypoint in waypoints.dropFirst() {
      guard !Task.isCancelled else { return }
      // ArcGIS's globe interpolation can choose a high curved path and rotate
      // to pitch 1 degree. Assign a deterministic 10 fps geographic path so
      // every intermediate camera remains in the authored altitude/pitch
      // envelope without forcing 60 fps terrain tile churn.
      let frameCount = max(Int((waypoint.duration * 10).rounded()), 1)
      let fromLocation = previousCamera.location
      let toLocation = waypoint.camera.location
      let fromAltitude = fromLocation.z ?? 0
      let toAltitude = toLocation.z ?? fromAltitude
      for frameIndex in 1...frameCount {
        guard !Task.isCancelled else { return }
        let linearAmount = Double(frameIndex) / Double(frameCount)
        let amount = linearAmount * linearAmount * (3 - 2 * linearAmount)
        let camera = Camera(
          latitude: fromLocation.y + (toLocation.y - fromLocation.y) * amount,
          longitude: fromLocation.x + (toLocation.x - fromLocation.x) * amount,
          altitude: fromAltitude + (toAltitude - fromAltitude) * amount,
          heading: previousCamera.heading
            + (waypoint.camera.heading - previousCamera.heading) * amount,
          pitch: previousCamera.pitch
            + (waypoint.camera.pitch - previousCamera.pitch) * amount,
          roll: previousCamera.roll
            + (waypoint.camera.roll - previousCamera.roll) * amount
        )
        proxy.setViewpointCamera(camera)
        try? await Task.sleep(for: .milliseconds(100))
      }
      previousCamera = waypoint.camera
    }
  }

  private var buildWeekCloudTour: [(camera: Camera, duration: Double)] {
    let center = volumeCycloneFocus.map {
      CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude)
    } ?? target.coordinate
    // Fly roughly 15--18 km south of the multicell wall. A fixed eastward
    // heading put the developed tower above the upper-left bezel and showed
    // only its flat-looking underside. Turn progressively toward the storm as
    // distance closes, hold beside the 2--4 km cauliflower lobes for the full
    // vertical silhouette, then climb through the feeder side and depart
    // above it. Flying at 900 m exposed only the deliberately darker cloud
    // base and made every correctly tall cell read as one flat ceiling.
    let waypoints: [(
      latitude: Double,
      longitude: Double,
      altitude: Double,
      heading: Double,
      pitch: Double,
      duration: Double
    )] = [
      (center.latitude - 0.12, center.longitude - 0.60, 1_200, 79, 89, 2.8),
      (center.latitude - 0.12, center.longitude - 0.45, 1_350, 72, 89, 3.6),
      (center.latitude - 0.12, center.longitude - 0.32, 1_500, 64, 89, 3.6),
      (center.latitude - 0.12, center.longitude - 0.23, 1_650, 56, 89, 3.6),
      (center.latitude - 0.12, center.longitude - 0.16, 1_850, 46, 89, 3.6),
      (center.latitude - 0.10, center.longitude - 0.10, 2_150, 38, 89, 3.6),
      (center.latitude - 0.07, center.longitude - 0.05, 2_600, 29, 88, 3.6),
      (center.latitude - 0.005, center.longitude - 0.005, 3_800, 35, 86, 4.0),
    ]
    return waypoints.map { waypoint in
      (
        Camera(
          latitude: waypoint.latitude,
          longitude: waypoint.longitude,
          altitude: waypoint.altitude,
          heading: waypoint.heading,
          pitch: waypoint.pitch,
          roll: 0
        ),
        waypoint.duration
      )
    }
  }

  private var buildWeekRegionalOverviewCamera: Camera {
    Camera(
      latitude: 37.70,
      longitude: 137.30,
      altitude: 4_200_000,
      heading: 0,
      pitch: 10,
      roll: 0
    )
  }

  private var volumeCycloneFocus: RegionalTropicalCycloneCandidate? {
    guard usesBuildWeekStormVolume else { return cycloneFocus }
    return RegionalTropicalCycloneCandidate(
      latitude: 37.70,
      longitude: 137.30,
      confidence: 1,
      cyclonicVorticity: 0.000_12,
      isOfficial: false,
      markerTitle: "BuildWeek 合成発達低気圧"
    )
  }

  private var precipitationIsVisible: Bool {
#if DEBUG
    if ProcessInfo.processInfo.arguments.contains("--arcgis-cloud-only-test") {
      return false
    }
#endif
    return showsPrecipitation && weatherIsVisible
  }

  private static func presentationDaylightDate(for date: Date) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3_600) ?? .gmt
    var components = calendar.dateComponents([.year, .month, .day], from: date)
    components.hour = 12
    components.minute = 15
    components.second = 0
    return calendar.date(from: components) ?? date
  }

  private static func altitudeText(_ altitude: Double) -> String {
    guard altitude.isFinite else { return "--" }
    if altitude >= 1_000 {
      return String(format: "%.1f km", altitude / 1_000)
    }
    return "\(Int(max(altitude, 0).rounded())) m"
  }

  private struct WeatherLOD {
    let canopy: Float
    let surfaceImages: Float
    let farClouds: Float
    let nearClouds: Float
    let rain: Float
    let volume: Float
  }

  fileprivate static func applyWeatherLOD(
    to graphicsOverlays: [GraphicsOverlay],
    imageOverlays: [ImageOverlay],
    altitude: Double,
    pitch: Double,
    isVisible: Bool,
    isDemoWeather: Bool = false,
    response: Float = 1
  ) {
    guard isVisible else {
      graphicsOverlays.forEach { $0.opacity = 0 }
      imageOverlays.forEach { $0.opacity = 0 }
      return
    }

    let lod = weatherLOD(
      altitude: altitude,
      pitch: pitch,
      isDemoWeather: isDemoWeather
    )
    let response = min(max(response, 0), 1)
    func blended(_ current: Float, _ target: Float) -> Float {
      current + (target - current) * response
    }
    // Every native image overlay is one geographic tile of the same canopy.
    // Keeping one opacity across the mosaic prevents tile boundaries during
    // the handoff to the near-camera Metal volume.
    for overlay in imageOverlays {
      overlay.opacity = blended(overlay.opacity, lod.canopy)
    }
    for overlay in graphicsOverlays {
      switch overlay.id {
      case Regional3DArcGISWeatherOverlayRenderer.rainOverlayID:
        overlay.opacity = blended(overlay.opacity, lod.rain)
      case Regional3DArcGISWeatherOverlayRenderer.farCloudOverlayID:
        overlay.opacity = blended(overlay.opacity, lod.farClouds)
      case Regional3DArcGISWeatherOverlayRenderer.nearCloudOverlayID:
        overlay.opacity = blended(overlay.opacity, lod.nearClouds)
      default:
        overlay.opacity = 0
      }
    }
  }

  private static func weatherLOD(
    altitude: Double,
    pitch: Double,
    isDemoWeather: Bool = false
  ) -> WeatherLOD {
    guard altitude.isFinite, pitch.isFinite else {
      return WeatherLOD(
        canopy: 0,
        surfaceImages: 0,
        farClouds: 0,
        nearClouds: 0,
        rain: 0,
        volume: 0
      )
    }

    let altitude = max(altitude, 0)
    let pitch = min(max(pitch, 0), 90)
    let highAltitude = smoothstep(30_000, 105_000, altitude)
    let obliqueView = smoothstep(34, 70, pitch)
    let atmosphericReach = 1 - smoothstep(
      isDemoWeather ? 720_000 : 650_000,
      isDemoWeather ? 1_350_000 : 1_550_000,
      altitude
    )
    // ArcGIS owns the globe-scale satellite canopy. Restrict the costly local
    // ray march to the lower-atmosphere handoff where parallax and cloud entry
    // are actually visible.
    let obliqueVolume = smoothstep(18, 55, pitch)
    let overviewVolume = smoothstep(10_000, 45_000, altitude) * 0.90
    // Let the georeferenced satellite canopy remain the broad silhouette down
    // to flight altitude. The former 52 km hard ownership boundary made the
    // procedural volume suddenly become the entire cloud while its small
    // billows were still viewed from tens of kilometres away.
    // The Metal pass also owns three inexpensive map-registered carrier
    // slices beyond its near ray-march range. Fading the entire pass by 90 km
    // hid those slices while the focus-locked ArcGIS camera was still
    // 70--140 km horizontally from the cloud, creating a clear-air gap before
    // the final cloud-entry fog. Keep the pass opaque through that middle
    // approach; its sampling budget is unchanged.
    let localAtmosphere = 1 - smoothstep(
      isDemoWeather ? 50_000 : 52_000,
      isDemoWeather ? 108_000 : 125_000,
      altitude
    )
    let volume = atmosphericReach
      * max(obliqueVolume, overviewVolume)
      * localAtmosphere
    let nearCloudBase = (1 - smoothstep(55_000, 105_000, altitude))
      * smoothstep(34, 68, pitch)
    // The photographic puffs are retained only as a low-cost fallback.  Once
    // the ray marcher is visible they must not read as flat duplicate clouds.
    let nearClouds = nearCloudBase * (1 - volume) * 0.30
    var farClouds = smoothstep(20_000, 48_000, altitude)
      * (1 - smoothstep(108_000, 150_000, altitude))
      * (0.35 + obliqueView * 0.65)
    farClouds *= (1 - volume * 0.72) * (1 - nearClouds * 0.65)

    // A top-down camera keeps the georeferenced satellite canopy visible while
    // an oblique low camera progressively hands off to the photographic cloud
    // clusters. Their ranges deliberately overlap, preventing a blank altitude
    // band during the 120 km to 13 km approach.
    let canopyBase = max(0.10 + highAltitude * 0.80, (1 - obliqueView) * 0.58)
    let flatLayerHandoff = 1 - smoothstep(
      isDemoWeather ? 0.24 : 0.55,
      isDemoWeather ? 0.92 : 0.98,
      Double(volume)
    )
    // At a steep pitch the ground target can remain roughly 100 km away even
    // when camera altitude is only 20 km. The local 37 km ray march cannot yet
    // reach that cloud, so retain a modest, globe-registered middle-distance
    // deck. Fade it below 9 km before the camera fog/volume owns cloud entry.
    let middleDistanceCanopy = smoothstep(55, 78, pitch)
      * smoothstep(9_000, 18_000, altitude)
      * (1 - smoothstep(32_000, 52_000, altitude))
      * 0.38
    let flightTransitionCanopy = obliqueView
      * smoothstep(36_000, 48_000, altitude)
      * (1 - smoothstep(58_000, 82_000, altitude))
      * 0.30
    var canopy = max(
      max(canopyBase * flatLayerHandoff, middleDistanceCanopy),
      flightTransitionCanopy
    )
    if isDemoWeather {
      // The previous pitch-dependent suppression independently zeroed the
      // native canopy around 180--240 km while the finite local ray march was
      // still unable to reach the lower atmosphere. That produced the exact
      // visible sequence from the physical device: flat cloud at 400 km,
      // empty sky at 220 km, then detached gray pieces at 90 km. One shared
      // volume progress now owns the whole cross-fade. From orbit the native
      // image supplies the synoptic silhouette; as the physically registered
      // ray march becomes reachable it replaces that image continuously.
      canopy = canopyBase * flatLayerHandoff * 0.74
    }
    let surfaceImages = max(highAltitude * 0.78, (1 - obliqueView) * 0.62)
      * flatLayerHandoff
    // The native rain picture marker is only a middle-distance fallback. Once
    // the Metal atmosphere owns the local view it becomes a giant dark card
    // across the terrain and duplicates the flight-level mist/droplets.
    let rain = nearCloudBase
      * smoothstep(46, 70, pitch)
      * (1 - volume)
    return WeatherLOD(
      canopy: Float(min(max(canopy, 0), 0.92)),
      surfaceImages: Float(min(max(surfaceImages, 0), 0.82)),
      // The synthetic showcase has one map-locked source of truth. Keep the
      // legacy billboard fallbacks out of that route: at 70--100 km their
      // perspective-sized sprites were the isolated "dust clouds" seen above
      // the horizon. Live weather retains the inexpensive fallback layers.
      farClouds: isDemoWeather ? 0 : Float(min(max(farClouds * 0.52, 0), 0.52)),
      nearClouds: isDemoWeather ? 0 : Float(min(max(nearClouds, 0), 0.30)),
      rain: isDemoWeather ? 0 : Float(min(max(rain * 0.82, 0), 0.82)),
      volume: Float(min(max(volume, 0), 1))
    )
  }

  /// Publishes an ArcGIS globe camera into the flat, locally metric weather
  /// domain used by the Metal atmosphere pass.  X is east, Y is altitude and
  /// +Z is south in both Regional3D renderers.
  fileprivate static func publishCompositeCamera(
    _ camera: Camera,
    horizontalFieldOfView: Double,
    prefersResponsiveUpdates: Bool,
    to state: Regional3DCompositeCameraState
  ) {
    let latitude = min(max(camera.location.y, -85), 85)
    let longitude = camera.location.x
    let mapPosition = Regional3DMapDomain.position(
      latitude: latitude,
      longitude: longitude
    )
    let unitsPerMeter = worldUnitsPerMeter(at: latitude)
    let altitude = Float(max(camera.location.z ?? 0, 0)) * unitsPerMeter

    let heading = Float(camera.heading * .pi / 180)
    let pitch = Float(min(max(camera.pitch, 0), 90) * .pi / 180)
    let forward = simd_normalize(SIMD3<Float>(
      sin(heading) * sin(pitch),
      -cos(pitch),
      -cos(heading) * sin(pitch)
    ))
    let worldUp = SIMD3<Float>(0, 1, 0)
    var right = simd_cross(forward, worldUp)
    if simd_length_squared(right) < 0.000_001 {
      right = SIMD3<Float>(1, 0, 0)
    } else {
      right = simd_normalize(right)
    }
    var up = simd_normalize(simd_cross(right, forward))
    let roll = Float(camera.roll * .pi / 180)
    if abs(roll) > 0.000_1 {
      let unrolledRight = right
      right = unrolledRight * cos(roll) + up * sin(roll)
      up = up * cos(roll) - unrolledRight * sin(roll)
    }

    let fieldOfView = min(max(horizontalFieldOfView, 18), 105)
    let fovRadians = Float(fieldOfView * .pi / 180)
    // 14 km includes deep cumulonimbus while preserving the same physical
    // vertical scale as ArcGIS terrain.  The shader's uncompressed ceiling is
    // 0.34 world unit, hence the conversion below.
    let physicalCloudCeiling = unitsPerMeter * 14_000
    let verticalCompression = min(max(physicalCloudCeiling / 0.34, 0.008), 0.045)
    state.publish(
      position: SIMD3<Float>(mapPosition.x, altitude, mapPosition.y),
      forward: forward,
      right: right,
      up: up,
      fovScale: tan(fovRadians * 0.5),
      usesHorizontalFov: true,
      verticalCompressionOverride: verticalCompression,
      prefersResponsiveUpdates: prefersResponsiveUpdates,
      distance: max(altitude, 0.01)
    )
  }

  private static func worldUnitsPerMeter(at latitude: Double) -> Float {
    let metersPerMapPoint = MKMetersPerMapPointAtLatitude(latitude)
    guard metersPerMapPoint.isFinite, metersPerMapPoint > 0 else { return 0.000_000_28 }
    return Float(
      Double(Regional3DMapDomain.planeDepth)
        / (Regional3DMapDomain.mapRect.height * metersPerMapPoint)
    )
  }

  private static func smoothstep(_ lower: Double, _ upper: Double, _ value: Double) -> Double {
    guard upper > lower else { return value >= upper ? 1 : 0 }
    let amount = min(max((value - lower) / (upper - lower), 0), 1)
    return amount * amount * (3 - 2 * amount)
  }
}
