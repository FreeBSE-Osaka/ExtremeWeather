import CoreLocation
import Foundation

enum Regional3DWeatherDemoScenario: String, CaseIterable, Identifiable {
  case buildWeekStorm
  case intenseTyphoon
  case japanLow
  case winterMonsoon

  var id: String { rawValue }

  var title: String {
    switch self {
    case .buildWeekStorm: "Build Week 荒天ショーケース"
    case .intenseTyphoon: "目の明瞭な強い台風"
    case .japanLow: "日本へ接近する低気圧"
    case .winterMonsoon: "明確な冬型と雪雲"
    }
  }

  var shortTitle: String {
    switch self {
    case .buildWeekStorm: "荒天ショーケース"
    case .intenseTyphoon: "強い台風"
    case .japanLow: "日本付近の低気圧"
    case .winterMonsoon: "冬型・雪雲"
    }
  }

  var summary: String {
    switch self {
    case .buildWeekStorm:
      "南海上の台風、日本海の発達低気圧、切れ目のある前線雲と雲中の強雨を確認できます。"
    case .intenseTyphoon:
      "反時計回りの暴風、明瞭な眼、眼壁の強雨を確認できます。"
    case .japanLow:
      "低気圧性循環、前線状の雲、強風で斜めに流れる雨を確認できます。"
    case .winterMonsoon:
      "北西季節風、日本海の筋状雲、山地で強まる雪雲診断を確認できます。"
    }
  }

  var englishTitle: String {
    switch self {
    case .buildWeekStorm: "Build Week Severe-Weather Showcase"
    case .intenseTyphoon: "Intense Typhoon with a Clear Eye"
    case .japanLow: "Developing Low Approaching Japan"
    case .winterMonsoon: "Winter Monsoon and Snow Clouds"
    }
  }

  var englishShortTitle: String {
    switch self {
    case .buildWeekStorm: "Severe-Weather Showcase"
    case .intenseTyphoon: "Intense Typhoon"
    case .japanLow: "Low near Japan"
    case .winterMonsoon: "Winter Snow Clouds"
    }
  }

  var englishSummary: String {
    switch self {
    case .buildWeekStorm:
      "A 3D reconstruction shaped from the supplied satellite reference: a southern typhoon, frontal cloud across Japan, and heavy rain beneath the canopy."
    case .intenseTyphoon:
      "A clear eye, counter-clockwise winds, and intense eyewall rain."
    case .japanLow:
      "Cyclonic flow, frontal cloud bands, and wind-driven rain near Japan."
    case .winterMonsoon:
      "Northwesterly monsoon flow, Sea-of-Japan cloud streets, and terrain-enhanced snow clouds."
    }
  }

  var systemImage: String {
    switch self {
    case .buildWeekStorm: "cloud.bolt.rain.fill"
    case .intenseTyphoon: "hurricane"
    case .japanLow: "cloud.bolt.rain.fill"
    case .winterMonsoon: "snowflake"
    }
  }

  var focusCoordinate: CLLocationCoordinate2D {
    switch self {
    case .buildWeekStorm:
      // A point south of Shikoku keeps both the satellite-reference typhoon
      // and the frontal canopy across Japan inside the opening flight frame.
      CLLocationCoordinate2D(latitude: 31.8, longitude: 134.0)
    case .intenseTyphoon:
      CLLocationCoordinate2D(latitude: 20.0, longitude: 135.0)
    case .japanLow:
      CLLocationCoordinate2D(latitude: 38.0, longitude: 139.0)
    case .winterMonsoon:
      CLLocationCoordinate2D(latitude: 38.5, longitude: 137.0)
    }
  }

  var appleMapDistance: CLLocationDistance {
    switch self {
    case .buildWeekStorm: 720_000
    case .intenseTyphoon: 560_000
    case .japanLow: 720_000
    case .winterMonsoon: 620_000
    }
  }

  var cycloneMarker: RegionalTropicalCycloneCandidate? {
    switch self {
    case .buildWeekStorm:
      return RegionalTropicalCycloneCandidate(
        latitude: 37.70,
        longitude: 137.30,
        confidence: 1,
        cyclonicVorticity: 0.000_12,
        isOfficial: false,
        markerTitle: "BuildWeek 合成発達低気圧"
      )
    case .intenseTyphoon:
      return RegionalTropicalCycloneCandidate(
        latitude: focusCoordinate.latitude,
        longitude: focusCoordinate.longitude,
        confidence: 1,
        cyclonicVorticity: 0.000_18,
        isOfficial: false,
        markerTitle: "デモ 強い台風"
      )
    case .japanLow, .winterMonsoon:
      return nil
    }
  }

  func makeFrame(validTime: Date = Date()) -> RegionalWeatherFrame {
    let renderedValidTime = self == .buildWeekStorm
      ? localDaylightDate(on: validTime)
      : validTime
    // The showcase needs enough horizontal samples for the deterministic
    // mesoscale texture to survive ArcGIS's 768 px globe canopy. A 0.5-degree
    // grid reduced each convective cluster to a soft circular stamp.
    let width = self == .buildWeekStorm ? 281 : 141
    let height = self == .buildWeekStorm ? 221 : 111
    let count = width * height
    var total = [Float](repeating: 0, count: count)
    var low = total
    var middle = total
    var high = total
    var precipitation = total
    var cloud700 = total
    var cloud500 = total
    var cloud300 = total
    var humidity700 = total
    var humidity500 = total
    var humidity300 = total
    var omega700 = total
    var omega500 = total
    var omega300 = total
    var u700 = total
    var u500 = total
    var u300 = total
    var v700 = total
    var v500 = total
    var v300 = total
    var temperature700 = total
    var temperature500 = total
    var temperature300 = total
    var pressure = total
    var height500 = total
    var temperature850 = total

    for row in 0..<height {
      let latitude = 55.0 - Double(row) * 55.0 / Double(height - 1)
      for column in 0..<width {
        let longitude = 100.0 + Double(column) * 70.0 / Double(width - 1)
        let index = row * width + column
        let sample = sample(latitude: latitude, longitude: longitude)
        total[index] = sample.total
        low[index] = sample.low
        middle[index] = sample.middle
        high[index] = sample.high
        precipitation[index] = sample.precipitation
        cloud700[index] = sample.low
        cloud500[index] = sample.middle
        cloud300[index] = sample.high
        humidity700[index] = sample.humidity700
        humidity500[index] = sample.humidity500
        humidity300[index] = sample.humidity300
        omega700[index] = sample.omega700
        omega500[index] = sample.omega500
        omega300[index] = sample.omega300
        u700[index] = sample.u700
        u500[index] = sample.u500
        u300[index] = sample.u300
        v700[index] = sample.v700
        v500[index] = sample.v500
        v300[index] = sample.v300
        temperature700[index] = sample.temperature700
        temperature500[index] = sample.temperature500
        temperature300[index] = sample.temperature300
        pressure[index] = sample.pressure
        height500[index] = sample.height500
        temperature850[index] = sample.temperature850
      }
    }

    return RegionalWeatherFrame(
      forecastHour: 0,
      validTime: renderedValidTime,
      width: width,
      height: height,
      latitudeFirst: 55,
      longitudeFirst: 100,
      latitudeLast: 0,
      longitudeLast: 170,
      latitudeIncrement: 55 / Double(height - 1),
      longitudeIncrement: 70 / Double(width - 1),
      cloudLayerMode: .threeLayer,
      totalCloud: total,
      lowCloud: low,
      middleCloud: middle,
      highCloud: high,
      precipitationMMH: precipitation,
      verticalCloudFields: RegionalVerticalCloudFields(
        cloudCover700: cloud700,
        cloudCover500: cloud500,
        cloudCover300: cloud300,
        relativeHumidity700: humidity700,
        relativeHumidity500: humidity500,
        relativeHumidity300: humidity300,
        verticalVelocity700: omega700,
        verticalVelocity500: omega500,
        verticalVelocity300: omega300,
        uWind700: u700,
        uWind500: u500,
        uWind300: u300,
        vWind700: v700,
        vWind500: v500,
        vWind300: v300,
        temperature700: temperature700,
        temperature500: temperature500,
        temperature300: temperature300
      ),
      synopticFields: RegionalSynopticFields(
        meanSeaLevelPressureHPa: pressure,
        geopotentialHeight500M: height500,
        temperature850K: temperature850,
        relativeHumidity700: humidity700,
        uWind300: u300,
        vWind300: v300,
        verticalVelocity500: omega500
      )
    )
  }

  private func sample(latitude: Double, longitude: Double) -> DemoSample {
    switch self {
    case .buildWeekStorm:
      buildWeekStormSample(latitude: latitude, longitude: longitude)
    case .intenseTyphoon:
      intenseTyphoonSample(latitude: latitude, longitude: longitude)
    case .japanLow:
      japanLowSample(latitude: latitude, longitude: longitude)
    case .winterMonsoon:
      winterMonsoonSample(latitude: latitude, longitude: longitude)
    }
  }

  private func buildWeekStormSample(latitude: Double, longitude: Double) -> DemoSample {
    // A deliberately synthetic severe-weather showcase. It is shaped as one
    // developed Sea-of-Japan low with a broken comma head, a trailing cold
    // front and a much narrower warm-front shield. The previous row of eight
    // circular cells followed the islands too faithfully and looked pasted on.
    let lowCenterLatitude = 37.70
    let lowCenterLongitude = 137.30
    let x = (longitude - lowCenterLongitude) * cos(lowCenterLatitude * .pi / 180)
    let y = latitude - lowCenterLatitude
    let radius = max(hypot(x, y), 0.001)
    let theta = atan2(y, x)

    // Deterministic multi-scale texture keeps the modeled system stable while
    // preventing its broad synoptic envelopes from becoming one Japan-shaped
    // sheet. These waves modulate coverage only; the low/front geometry still
    // decides where cloud is meteorologically allowed to exist.
    let textureA = (sin((longitude - 124) * 1.17 + (latitude - 28) * 0.73) + 1) * 0.5
    let textureB = (sin((longitude - 131) * 2.43 - (latitude - 35) * 1.61) + 1) * 0.5
    let textureC = (sin((longitude - 138) * 4.12 + (latitude - 39) * 2.77) + 1) * 0.5
    let geographicX = longitude - 100
    let geographicY = latitude
    let mesoscaleNoise = fractalWeatherNoise(
      x: geographicX * 0.34,
      y: geographicY * 0.34,
      seed: 0xA341_316C
    )
    let convectiveNoise = fractalWeatherNoise(
      x: geographicX * 0.78,
      y: geographicY * 0.78,
      seed: 0xC801_3EA4
    )
    let mesoscaleTexture = clamp(
      mesoscaleNoise * 0.64
        + convectiveNoise * 0.20
        + textureA * 0.08
        + textureB * 0.05
        + textureC * 0.03
    )
    let commaLobes = pow(max((cos(theta * 2.15 - radius * 1.08) + 1) * 0.5, 0), 2.2)
    let commaSector = smoothstep(0.05, 0.88, (cos(theta - 0.78) + 1) * 0.5)
    let commaBreakup = smoothstep(
      0.28,
      0.73,
      commaLobes * 0.42 + mesoscaleTexture * 0.58
    )
    let commaCore = gaussian(x, center: 0.75, radius: 2.75)
      * gaussian(y, center: 1.05, radius: 2.45)
    let commaWrap = gaussian(radius, center: 2.35, radius: 2.85)
      * commaSector
    let commaHead = clamp(
      (commaCore * 0.86 + commaWrap * 0.24)
        * (0.34 + commaBreakup * 0.58 + mesoscaleTexture * 0.20)
    )
    let commaShield = gaussian(x, center: 1.10, radius: 3.85)
      * gaussian(y, center: 1.25, radius: 3.25)
      * commaSector
      * (0.10 + mesoscaleTexture * 0.46)

    // The cold front trails steeply southwest from the low and crosses only
    // parts of western Japan. It no longer traces the entire archipelago.
    let coldFrontLatitude = lowCenterLatitude
      + (longitude - lowCenterLongitude) * 0.66
      + sin((longitude - 131.0) * 0.83) * 0.34
      + (textureA - 0.5) * 0.42
    let coldFrontDistance = latitude - coldFrontLatitude
    let coldFrontEnvelope = smoothstep(126.0, 129.0, longitude)
      * (1 - smoothstep(137.0, 139.1, longitude))
    let coldFrontBreakup = smoothstep(
      0.36,
      0.72,
      mesoscaleTexture * 0.68 + convectiveNoise * 0.32
    )
    let coldFront = gaussian(coldFrontDistance, center: 0, radius: 1.08)
      * coldFrontEnvelope
      * (0.12 + coldFrontBreakup * 0.94)

    // A narrow warm-front shield extends east of the center, mostly over the
    // Pacific. Its gentle undulation separates it from the trailing front.
    let warmFrontLatitude = 37.85
      + (longitude - lowCenterLongitude) * 0.10
      + sin((longitude - 137.0) * 0.72) * 0.30
    let warmFrontDistance = latitude - warmFrontLatitude
    let warmFrontEnvelope = smoothstep(136.0, 138.0, longitude)
      * (1 - smoothstep(144.0, 146.0, longitude))
    let warmFrontBreakup = smoothstep(
      0.30,
      0.76,
      mesoscaleTexture * 0.66 + convectiveNoise * 0.34
    )
    let warmFront = gaussian(warmFrontDistance, center: 0, radius: 1.05)
      * warmFrontEnvelope
      * (0.14 + warmFrontBreakup * 0.72)

    // Embedded convection is clustered along the two fronts and around the
    // bent-back occlusion. The former cosine waves still placed their maxima
    // at a regular interval, which became a row of similarly sized bumps once
    // the volume was viewed from above. Deterministic, differently oriented
    // fractal fields retain repeatable demo data without any visible period.
    let coldCellTexture = fractalWeatherNoise(
      x: (longitude - 124.0) * 0.92 + coldFrontDistance * 0.24,
      y: coldFrontDistance * 1.36 - (longitude - 132.0) * 0.18,
      seed: 0x6A09_E667
    )
    let warmCellTexture = fractalWeatherNoise(
      x: (longitude - 136.0) * 1.08 - warmFrontDistance * 0.21,
      y: warmFrontDistance * 1.52 + (longitude - 140.0) * 0.15,
      seed: 0xBB67_AE85
    )
    let coldCells = coldFront
      * smoothstep(
        0.38,
        0.72,
        coldCellTexture * 0.58
          + mesoscaleTexture * 0.24
          + convectiveNoise * 0.18
      )
    let warmCells = warmFront
      * smoothstep(
        0.40,
        0.74,
        warmCellTexture * 0.60
          + convectiveNoise * 0.25
          + mesoscaleNoise * 0.15
      )
    let lowCoreEnvelope = gaussian(radius, center: 1.05, radius: 1.38)
      * (1 - smoothstep(2.0, 3.7, radius))
    let lowCoreCells = lowCoreEnvelope
      * smoothstep(0.28, 0.70, mesoscaleNoise * 0.48 + convectiveNoise * 0.34 + commaLobes * 0.18)
    let developedCore = gaussian(latitude, center: 37.65, radius: 0.95)
      * gaussian(longitude, center: 137.25, radius: 1.35)
      * (0.38 + mesoscaleTexture * 0.62)
    let hokkaidoTrough = gaussian(latitude, center: 43.15, radius: 1.35)
      * gaussian(longitude, center: 143.0, radius: 2.4)
      * smoothstep(0.38, 0.74, mesoscaleNoise * 0.62 + convectiveNoise * 0.38)
    let towers = clamp(
      coldCells * 1.04
        + warmCells * 0.72
        + lowCoreCells * 1.18
        + developedCore * 1.08
        + commaHead * commaBreakup * 0.52
        + hokkaidoTrough * 0.76
    )

    // Upper anvils spread downwind from the front and low. A dry slot curls
    // into the low so the national canopy is broken and meteorological rather
    // than one opaque white sheet.
    let anvilA = gaussian(coldFrontDistance, center: 0.65, radius: 1.55)
      * coldFrontEnvelope
      * (0.10 + coldFrontBreakup * 0.48)
    let anvilB = gaussian(warmFrontDistance, center: 0.80, radius: 1.75)
      * warmFrontEnvelope
      * (0.10 + warmFrontBreakup * 0.50)
    let stratiformShield = gaussian(radius, center: 2.5, radius: 3.15)
      * commaSector
      * (0.07 + mesoscaleTexture * 0.42)
    let drySlot = gaussian(latitude, center: 37.4, radius: 1.35)
      * gaussian(longitude, center: 134.7, radius: 1.75)
    let inflowDeck = gaussian(coldFrontDistance, center: -1.3, radius: 1.85)
      * coldFrontEnvelope
      * (0.05 + coldFrontBreakup * 0.30)

    // Satellite-inspired southern typhoon and moisture conveyor. The user
    // references are used only for their synoptic composition; no third-party
    // pixels, labels or watermark are bundled in the app. A clear eye, broken
    // central dense overcast and two logarithmic bands make the orbital demo
    // immediately legible, while the feeder band joins the extratropical low
    // instead of covering the Japanese islands with one uniform white sheet.
    let tropicalCenterLatitude = 24.9
    let tropicalCenterLongitude = 131.9
    let tropicalX = (longitude - tropicalCenterLongitude)
      * cos(tropicalCenterLatitude * .pi / 180)
    let tropicalY = latitude - tropicalCenterLatitude
    let tropicalRadius = max(hypot(tropicalX, tropicalY), 0.001)
    let tropicalTheta = atan2(tropicalY, tropicalX)
    let tropicalEyeGate = smoothstep(0.54, 0.94, tropicalRadius)
    let tropicalEyewall = gaussian(
      tropicalRadius,
      center: 1.18,
      radius: 0.38
    ) * tropicalEyeGate
    let tropicalAsymmetry = clamp(0.68 + 0.32 * cos(tropicalTheta - 0.48))
    let tropicalCore = gaussian(
      tropicalRadius,
      center: 0.25,
      radius: 3.45
    )
      * tropicalEyeGate
      * (0.54 + tropicalAsymmetry * 0.34)
    let tropicalPhase = tropicalTheta * 2.30 - tropicalRadius * 1.24
    let tropicalPrimaryArm = pow(
      max((cos(tropicalPhase) + 1) * 0.5, 0),
      5.4
    )
    let tropicalSecondaryArm = pow(
      max((cos(tropicalPhase + 2.52) + 1) * 0.5, 0),
      6.2
    ) * 0.78
    let tropicalBandEnvelope = smoothstep(1.35, 2.10, tropicalRadius)
      * gaussian(tropicalRadius, center: 5.4, radius: 5.0)
    let tropicalBands = max(tropicalPrimaryArm, tropicalSecondaryArm)
      * tropicalBandEnvelope
      * (0.48 + tropicalAsymmetry * 0.40)
      * (0.64 + mesoscaleTexture * 0.42)
    let tropicalOutflow = gaussian(
      tropicalRadius,
      center: 2.4,
      radius: 5.2
    )
      * tropicalEyeGate
      * (0.08 + mesoscaleTexture * 0.26)
    let tropicalCloud = clamp(
      tropicalEyewall * 1.26
        + tropicalCore
        + tropicalBands * 1.08
        + tropicalOutflow
    )
    let tropicalAnvil = clamp(
      tropicalEyewall * 0.92
        + tropicalCore * 0.82
        + tropicalBands * 0.58
        + tropicalOutflow * 1.16
    )
    let tropicalRain = clamp(
      tropicalEyewall * 1.22
        + tropicalCore * 0.28
        + tropicalBands * 0.72
    )

    let conveyorLatitude = 32.2
      + (longitude - 132.0) * 0.40
      + sin((longitude - 134.0) * 0.62) * 0.34
    let conveyorDistance = latitude - conveyorLatitude
    let conveyorEnvelope = smoothstep(129.0, 131.5, longitude)
      * (1 - smoothstep(144.0, 147.0, longitude))
    let moistureConveyor = gaussian(
      conveyorDistance,
      center: 0,
      radius: 1.12
    )
      * conveyorEnvelope
      * (0.12 + mesoscaleTexture * 0.56 + convectiveNoise * 0.18)

    let dense = clamp(
      commaHead * 0.78
        + commaShield * 0.22
        + stratiformShield * 0.14
        + coldFront * 0.24
        + warmFront * 0.18
        + towers * 0.96
        + (anvilA + anvilB) * 0.16
        + inflowDeck * 0.06
        + tropicalCloud * 0.98
        + moistureConveyor * 0.42
        - drySlot * 0.90
    )
    let anvil = clamp(
      anvilA * 0.62 + anvilB * 0.72 + towers * 0.62 + commaHead * 0.70
        + hokkaidoTrough * 0.32
        + tropicalAnvil * 0.96
        + moistureConveyor * 0.34
    )
    let rainSignal = clamp(
      coldFront * 0.045
        + warmFront * 0.025
        + coldCells * 0.52
        + warmCells * 0.32
        + lowCoreCells * 1.04
        + developedCore * 1.06
        + towers * 0.72
        + commaHead * commaBreakup * 0.18
        + hokkaidoTrough * 0.44
        + tropicalRain * 0.94
        + moistureConveyor * 0.16
    )

    let speed = 11.0
      + 24.0 * gaussian(radius, center: 3.0, radius: 3.0)
      + 12.0 * max(coldFront, warmFront)
    let tangentX = -y / radius
    let tangentY = x / radius
    let inflowX = -x / radius
    let inflowY = -y / radius
    let u = Float(tangentX * speed + inflowX * 3.5 + 8.0)
    let v = Float(tangentY * speed + inflowY * 3.5 + 6.0)
    let extratropicalPressure = 966 + 50 * (1 - exp(-radius / 3.5))
    let tropicalPressure = 944 + 72 * (
      1 - exp(-pow(tropicalRadius / 3.0, 1.45))
    )
    let pressure = Float(min(extratropicalPressure, tropicalPressure))
    let warmSide = 1 - smoothstep(-2.5, 2.5, coldFrontDistance)

    return DemoSample(
      total: Float(dense),
      low: Float(clamp(
        coldFront * 0.28 + warmFront * 0.14 + towers * 0.72
          + commaShield * 0.25 + inflowDeck * 0.08
          + tropicalCloud * 0.68 + moistureConveyor * 0.30
      )),
      middle: Float(clamp(
        coldFront * 0.18 + warmFront * 0.20 + towers * 0.96
          + commaHead * 0.42 + stratiformShield * 0.10
          + tropicalCloud * 0.92 + moistureConveyor * 0.42
      )),
      high: Float(clamp(
        anvil * 0.90 + stratiformShield * 0.12
          + tropicalAnvil * 0.94 + moistureConveyor * 0.32
      )),
      precipitation: Float(rainSignal * 82),
      humidity700: Float(clamp(0.42 + dense * 0.48 + max(coldFront, warmFront) * 0.18)),
      humidity500: Float(clamp(0.36 + dense * 0.52 + towers * 0.24)),
      humidity300: Float(clamp(0.30 + anvil * 0.64)),
      omega700: Float(-0.03 - max(coldFront, warmFront) * 0.38 - towers * 0.66),
      omega500: Float(-0.03 - max(coldFront, warmFront) * 0.52 - towers * 1.02),
      omega300: Float(-0.02 - anvil * 0.34 - towers * 0.46),
      u700: u,
      u500: u * 1.13 + 3,
      u300: u * 1.42 + 12,
      v700: v,
      v500: v * 1.10,
      v300: v * 1.24,
      temperature700: Float(267 + warmSide * 8),
      temperature500: Float(248 + warmSide * 6),
      temperature300: Float(226 + warmSide * 4),
      pressure: pressure,
      height500: Float(5_420 + latitude * 2 - (1_012 - Double(pressure)) * 5.4),
      temperature850: Float(274 + warmSide * 11)
    )
  }

  private func intenseTyphoonSample(latitude: Double, longitude: Double) -> DemoSample {
    let centerLatitude = 20.0
    let centerLongitude = 135.0
    let x = (longitude - centerLongitude) * cos(centerLatitude * .pi / 180)
    let y = latitude - centerLatitude
    let radius = max(hypot(x, y), 0.001)
    let theta = atan2(y, x)
    // Keep the eye compact and clear, then build an asymmetric central dense
    // overcast and logarithmic rainbands. A radial baseline here previously
    // turned the storm into a smooth ring/fan regardless of viewing angle.
    let eyeGate = smoothstep(0.56, 0.96, radius)
    let eyewall = gaussian(radius, center: 1.28, radius: 0.38) * eyeGate
    let coreEnvelope = gaussian(radius, center: 0.0, radius: 3.7) * eyeGate
    let asymmetry = clamp(0.66 + 0.34 * cos(theta - 0.42))
    let primaryPhase = theta * 2.25 - radius * 1.22
    let secondaryPhase = theta * 2.25 - radius * 1.22 + 2.45
    let primaryArm = pow(max((cos(primaryPhase) + 1) * 0.5, 0), 6)
    let secondaryArm = pow(max((cos(secondaryPhase) + 1) * 0.5, 0), 7) * 0.82
    let bandEnvelope = smoothstep(1.35, 2.15, radius)
      * exp(-radius / 8.6)
      * gaussian(radius, center: 5.6, radius: 5.2)
    let spiral = max(primaryArm, secondaryArm) * bandEnvelope
    let outerBand = spiral * (0.68 + asymmetry * 0.44)
    let outflow = gaussian(radius, center: 2.8, radius: 5.2)
      * (0.16 + asymmetry * 0.26)
      * eyeGate
    let dense = clamp(
      eyewall * 1.24
        + coreEnvelope * (0.58 + asymmetry * 0.28)
        + outerBand * 1.08
        + outflow
    )
    let speed = 4.0
      + 48.0 * gaussian(radius, center: 1.55, radius: 1.18)
      + 18.0 * gaussian(radius, center: 4.8, radius: 3.4)
    let tangentX = -y / radius
    let tangentY = x / radius
    let inwardX = -x / radius
    let inwardY = -y / radius
    let u = Float(tangentX * speed + inwardX * min(speed * 0.12, 3.5))
    let v = Float(tangentY * speed + inwardY * min(speed * 0.12, 3.5))
    let rain = Float(clamp(eyewall * 1.34 + coreEnvelope * 0.28 + outerBand * 0.94) * 46)
    let pressure = Float(938 + 76 * (1 - exp(-pow(radius / 3.0, 1.48))))
    return DemoSample(
      total: Float(dense),
      low: Float(clamp(dense * 0.76 + outerBand * 0.30)),
      middle: Float(clamp(dense * 0.92 + eyewall * 0.18)),
      high: Float(clamp(eyewall + coreEnvelope * 0.82 + outflow * 1.12 + outerBand * 0.62)),
      precipitation: rain,
      humidity700: Float(clamp(0.48 + dense * 0.52)),
      humidity500: Float(clamp(0.40 + dense * 0.60)),
      humidity300: Float(clamp(0.34 + dense * 0.58)),
      omega700: Float(-0.04 - eyewall * 0.70 - outerBand * 0.18),
      omega500: Float(-0.03 - eyewall * 0.92 - outerBand * 0.22),
      omega300: Float(-0.02 - eyewall * 0.42 - outflow * 0.25),
      u700: u,
      u500: u * 1.06,
      u300: u * 1.18 + 4,
      v700: v,
      v500: v * 1.06,
      v300: v * 1.18,
      temperature700: Float(279 + gaussian(radius, center: 0, radius: 4) * 3),
      temperature500: Float(263 + gaussian(radius, center: 0, radius: 4) * 2),
      temperature300: 239,
      pressure: pressure,
      height500: Float(5_850 - (1_014 - Double(pressure)) * 6.2),
      temperature850: Float(292 + gaussian(radius, center: 0, radius: 4) * 3)
    )
  }

  private func japanLowSample(latitude: Double, longitude: Double) -> DemoSample {
    let centerLatitude = 38.0
    let centerLongitude = 139.0
    let x = (longitude - centerLongitude) * cos(centerLatitude * .pi / 180)
    let y = latitude - centerLatitude
    let radius = max(hypot(x, y), 0.001)
    let theta = atan2(y, x)
    let comma = gaussian(radius, center: 4.0, radius: 2.4)
      * clamp(0.52 + 0.62 * cos(theta - 0.55))
    let frontLatitude = 29.2 + (longitude - 123.0) * 0.47
      + sin((longitude - 126.0) * 0.35) * 1.0
    let frontalDistance = latitude - frontLatitude
    let frontalEnvelope = gaussian(longitude, center: 138.0, radius: 13.5)
    let front = gaussian(frontalDistance, center: 0, radius: 1.25) * frontalEnvelope
    let warmConveyor = gaussian(frontalDistance, center: 2.1, radius: 2.3)
      * gaussian(longitude, center: 143, radius: 12)
    let dense = clamp(comma * 0.92 + front * 0.96 + warmConveyor * 0.58)
    let speed = 5.0 + 27.0 * gaussian(radius, center: 3.2, radius: 2.9)
    let tangentX = -y / radius
    let tangentY = x / radius
    let u = Float(tangentX * speed + 5.0)
    let v = Float(tangentY * speed + 1.0)
    let rain = Float(clamp(front * 1.12 + comma * 0.72) * 24)
    let pressure = Float(978 + 40 * (1 - exp(-radius / 4.2)))
    return DemoSample(
      total: Float(dense),
      low: Float(clamp(front * 0.96 + comma * 0.72 + warmConveyor * 0.36)),
      middle: Float(clamp(front * 0.82 + comma * 0.88 + warmConveyor * 0.56)),
      high: Float(clamp(front * 0.66 + comma * 0.68 + warmConveyor * 0.92)),
      precipitation: rain,
      humidity700: Float(clamp(0.42 + dense * 0.57)),
      humidity500: Float(clamp(0.36 + dense * 0.61)),
      humidity300: Float(clamp(0.32 + dense * 0.52)),
      omega700: Float(-0.02 - front * 0.44 - comma * 0.22),
      omega500: Float(-0.02 - front * 0.58 - comma * 0.30),
      omega300: Float(-0.01 - warmConveyor * 0.30),
      u700: u,
      u500: u * 1.15,
      u300: u * 1.55 + 8,
      v700: v,
      v500: v * 1.15,
      v300: v * 1.35,
      temperature700: Float(269 + smoothstep(-5, 7, frontalDistance) * 8),
      temperature500: Float(250 + smoothstep(-5, 7, frontalDistance) * 7),
      temperature300: Float(229 + smoothstep(-5, 7, frontalDistance) * 5),
      pressure: pressure,
      height500: Float(5_480 + latitude * 3 - (1_012 - Double(pressure)) * 5.0),
      temperature850: Float(276 + smoothstep(-4, 6, frontalDistance) * 9)
    )
  }

  private func winterMonsoonSample(latitude: Double, longitude: Double) -> DemoSample {
    let japanSeaEnvelope = gaussian(longitude, center: 136.0, radius: 7.0)
      * gaussian(latitude, center: 39.5, radius: 7.2)
    let streetPhase = (longitude - 128.0) * 1.55 + (latitude - 33.0) * 2.35
    // Keep each modeled street broad enough to survive the same fractional
    // cloud-cover conversion used by live GFS/ECMWF frames. The former
    // positive-cosine spikes collapsed into a handful of soft white dots.
    let cloudStreet = pow((cos(streetPhase) + 1) * 0.5, 1.55) * japanSeaEnvelope
    let broadMoisture = japanSeaEnvelope * 0.18
    let coastAxis = 135.0 + (latitude - 35.0) * 0.52
    let coastBand = gaussian(longitude - coastAxis, center: 0, radius: 1.25)
      * gaussian(latitude, center: 38.5, radius: 5.7)
    let hokkaidoBand = gaussian(longitude, center: 141.0, radius: 2.2)
      * gaussian(latitude, center: 43.0, radius: 2.2)
    let snowBand = clamp(coastBand + hokkaidoBand * 0.82)
    let dense = clamp(broadMoisture + cloudStreet * 1.04 + snowBand * 0.62)
    let windBoost = 1 + japanSeaEnvelope * 0.38
    let u = Float(13.5 * windBoost)
    let v = Float(-9.5 * windBoost)
    let precipitation = Float(clamp(snowBand * (0.32 + cloudStreet * 0.78)) * 7.5)
    let westEast = clamp((longitude - 112) / 48)
    let pressure = Float(1_041 - westEast * 47 + sin(latitude * 0.24) * 2)
    return DemoSample(
      total: Float(dense),
      low: Float(clamp(dense * 1.05)),
      middle: Float(clamp(cloudStreet * 0.66 + snowBand * 0.52)),
      high: Float(clamp(broadMoisture * 0.22 + snowBand * 0.10)),
      precipitation: precipitation,
      humidity700: Float(clamp(0.52 + dense * 0.48)),
      humidity500: Float(clamp(0.38 + dense * 0.40)),
      humidity300: Float(clamp(0.25 + dense * 0.18)),
      omega700: Float(-0.03 - snowBand * 0.34 - cloudStreet * 0.12),
      omega500: Float(-0.01 - snowBand * 0.18),
      omega300: -0.01,
      u700: u,
      u500: u * 1.28,
      u300: u * 2.15,
      v700: v,
      v500: v * 1.20,
      v300: v * 0.82,
      temperature700: Float(256 + (55 - latitude) * 0.28),
      temperature500: Float(238 + (55 - latitude) * 0.23),
      temperature300: Float(218 + (55 - latitude) * 0.17),
      pressure: pressure,
      height500: Float(5_180 + (55 - latitude) * 8 + (longitude - 125) * 2),
      temperature850: Float(260 + (44 - latitude) * 0.42)
    )
  }

  private func gaussian(_ value: Double, center: Double, radius: Double) -> Double {
    exp(-pow((value - center) / max(radius, 0.000_1), 2))
  }

  private func clamp(_ value: Double) -> Double {
    min(max(value, 0), 1)
  }

  private func smoothstep(_ lower: Double, _ upper: Double, _ value: Double) -> Double {
    let amount = clamp((value - lower) / max(upper - lower, 0.000_1))
    return amount * amount * (3 - 2 * amount)
  }

  private func fractalWeatherNoise(
    x: Double,
    y: Double,
    seed: UInt64
  ) -> Double {
    var value = 0.0
    var normalization = 0.0
    var amplitude = 0.56
    var frequency = 1.0
    for octave in 0..<4 {
      value += weatherValueNoise(
        x: x * frequency,
        y: y * frequency,
        seed: seed &+ UInt64(octave) &* 0x9E37_79B9
      ) * amplitude
      normalization += amplitude
      amplitude *= 0.51
      frequency *= 2.03
    }
    return value / max(normalization, 0.000_001)
  }

  private func weatherValueNoise(x: Double, y: Double, seed: UInt64) -> Double {
    let x0 = Int(floor(x))
    let y0 = Int(floor(y))
    let xAmount = smoothstep(0, 1, x - Double(x0))
    let yAmount = smoothstep(0, 1, y - Double(y0))
    let topLeft = weatherHash(x0, y0, seed)
    let topRight = weatherHash(x0 + 1, y0, seed)
    let bottomLeft = weatherHash(x0, y0 + 1, seed)
    let bottomRight = weatherHash(x0 + 1, y0 + 1, seed)
    let top = topLeft + (topRight - topLeft) * xAmount
    let bottom = bottomLeft + (bottomRight - bottomLeft) * xAmount
    return top + (bottom - top) * yAmount
  }

  private func weatherHash(_ x: Int, _ y: Int, _ seed: UInt64) -> Double {
    var value = UInt64(bitPattern: Int64(x &* 73_856_093))
    value ^= UInt64(bitPattern: Int64(y &* 19_349_663))
    value ^= seed
    value = (value ^ (value >> 16)) &* 2_246_822_519
    value = (value ^ (value >> 13)) &* 3_266_489_917
    value ^= value >> 16
    return Double(value & 0x00FF_FFFF) / Double(0x0100_0000)
  }

  private func localDaylightDate(on date: Date) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 9 * 3_600) ?? .gmt
    var components = calendar.dateComponents([.year, .month, .day], from: date)
    components.hour = 12
    components.minute = 15
    components.second = 0
    return calendar.date(from: components) ?? date
  }
}

private struct DemoSample {
  let total: Float
  let low: Float
  let middle: Float
  let high: Float
  let precipitation: Float
  let humidity700: Float
  let humidity500: Float
  let humidity300: Float
  let omega700: Float
  let omega500: Float
  let omega300: Float
  let u700: Float
  let u500: Float
  let u300: Float
  let v700: Float
  let v500: Float
  let v300: Float
  let temperature700: Float
  let temperature500: Float
  let temperature300: Float
  let pressure: Float
  let height500: Float
  let temperature850: Float
}
