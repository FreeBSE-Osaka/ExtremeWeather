import Foundation

enum RegionalForecastModel: String, Codable, Equatable, Sendable {
  case gfs
  case ecmwfIFS
  case ecmwfAIFS
  case offline
}

enum RegionalCloudLayerMode: String, Codable, Equatable, Sendable {
  case threeLayer
  case totalOnly
}

struct RegionalVerticalCloudFields: Equatable {
  var cloudCover700: [Float]
  var cloudCover500: [Float]
  var cloudCover300: [Float]
  var relativeHumidity700: [Float]
  var relativeHumidity500: [Float]
  var relativeHumidity300: [Float]
  var verticalVelocity700: [Float]
  var verticalVelocity500: [Float]
  var verticalVelocity300: [Float]
  var uWind700: [Float]
  var uWind500: [Float]
  var uWind300: [Float]
  var vWind700: [Float]
  var vWind500: [Float]
  var vWind300: [Float]
  var temperature700: [Float]
  var temperature500: [Float]
  var temperature300: [Float]

  func isCompatible(count: Int) -> Bool {
    cloudCover700.count == count
      && cloudCover500.count == count
      && cloudCover300.count == count
      && relativeHumidity700.count == count
      && relativeHumidity500.count == count
      && relativeHumidity300.count == count
      && verticalVelocity700.count == count
      && verticalVelocity500.count == count
      && verticalVelocity300.count == count
      && uWind700.count == count
      && uWind500.count == count
      && uWind300.count == count
      && vWind700.count == count
      && vWind500.count == count
      && vWind300.count == count
      && temperature700.count == count
      && temperature500.count == count
      && temperature300.count == count
  }

  func interpolated(to next: RegionalVerticalCloudFields, fraction: Float) -> RegionalVerticalCloudFields? {
    let count = relativeHumidity700.count
    guard isCompatible(count: count), next.isCompatible(count: count) else { return nil }
    let amount = min(max(fraction, 0), 1)
    func blend(_ first: [Float], _ second: [Float]) -> [Float] {
      zip(first, second).map { $0 + ($1 - $0) * amount }
    }
    return RegionalVerticalCloudFields(
      cloudCover700: blend(cloudCover700, next.cloudCover700),
      cloudCover500: blend(cloudCover500, next.cloudCover500),
      cloudCover300: blend(cloudCover300, next.cloudCover300),
      relativeHumidity700: blend(relativeHumidity700, next.relativeHumidity700),
      relativeHumidity500: blend(relativeHumidity500, next.relativeHumidity500),
      relativeHumidity300: blend(relativeHumidity300, next.relativeHumidity300),
      verticalVelocity700: blend(verticalVelocity700, next.verticalVelocity700),
      verticalVelocity500: blend(verticalVelocity500, next.verticalVelocity500),
      verticalVelocity300: blend(verticalVelocity300, next.verticalVelocity300),
      uWind700: blend(uWind700, next.uWind700),
      uWind500: blend(uWind500, next.uWind500),
      uWind300: blend(uWind300, next.uWind300),
      vWind700: blend(vWind700, next.vWind700),
      vWind500: blend(vWind500, next.vWind500),
      vWind300: blend(vWind300, next.vWind300),
      temperature700: blend(temperature700, next.temperature700),
      temperature500: blend(temperature500, next.temperature500),
      temperature300: blend(temperature300, next.temperature300)
    )
  }
}

struct RegionalSynopticFields: Equatable {
  var meanSeaLevelPressureHPa: [Float]?
  var geopotentialHeight500M: [Float]?
  var temperature850K: [Float]?
  var relativeHumidity700: [Float]?
  var uWind300: [Float]?
  var vWind300: [Float]?
  var verticalVelocity500: [Float]?

  func interpolated(to next: RegionalSynopticFields, fraction: Float) -> RegionalSynopticFields {
    let amount = min(max(fraction, 0), 1)
    func blend(_ first: [Float]?, _ second: [Float]?) -> [Float]? {
      guard let first, let second, first.count == second.count else {
        return amount < 0.5 ? first : second
      }
      return zip(first, second).map { $0 + ($1 - $0) * amount }
    }
    return RegionalSynopticFields(
      meanSeaLevelPressureHPa: blend(meanSeaLevelPressureHPa, next.meanSeaLevelPressureHPa),
      geopotentialHeight500M: blend(geopotentialHeight500M, next.geopotentialHeight500M),
      temperature850K: blend(temperature850K, next.temperature850K),
      relativeHumidity700: blend(relativeHumidity700, next.relativeHumidity700),
      uWind300: blend(uWind300, next.uWind300),
      vWind300: blend(vWind300, next.vWind300),
      verticalVelocity500: blend(verticalVelocity500, next.verticalVelocity500)
    )
  }
}

struct RegionalTropicalCycloneCandidate: Equatable {
  var latitude: Double
  var longitude: Double
  var confidence: Float
  var cyclonicVorticity: Float
  var isOfficial: Bool = false
  var markerTitle: String? = nil
}

struct RegionalWeatherFrame: Identifiable, Equatable {
  var forecastHour: Int
  var validTime: Date
  var width: Int
  var height: Int
  var latitudeFirst: Double
  var longitudeFirst: Double
  var latitudeLast: Double
  var longitudeLast: Double
  var latitudeIncrement: Double
  var longitudeIncrement: Double
  var cloudLayerMode: RegionalCloudLayerMode
  var totalCloud: [Float]
  var lowCloud: [Float]
  var middleCloud: [Float]
  var highCloud: [Float]
  var precipitationMMH: [Float]
  var verticalCloudFields: RegionalVerticalCloudFields? = nil
  var synopticFields: RegionalSynopticFields? = nil

  var id: Int { forecastHour }

  func latitude(forRow row: Int) -> Double {
    let direction = latitudeLast >= latitudeFirst ? 1.0 : -1.0
    return latitudeFirst + direction * latitudeIncrement * Double(row)
  }

  func longitude(forColumn column: Int) -> Double {
    let direction = longitudeLast >= longitudeFirst ? 1.0 : -1.0
    return longitudeFirst + direction * longitudeIncrement * Double(column)
  }

  func tropicalCycloneCandidate() -> RegionalTropicalCycloneCandidate? {
    let count = width * height
    guard width >= 7,
          height >= 7,
          totalCloud.count == count,
          precipitationMMH.count == count,
          let fields = verticalCloudFields,
          fields.isCompatible(count: count) else {
      return nil
    }

    func localMean(_ values: [Float], row: Int, column: Int, radius: Int) -> Float {
      var sum: Float = 0
      var samples: Float = 0
      for sampleRow in max(row - radius, 0)...min(row + radius, height - 1) {
        for sampleColumn in max(column - radius, 0)...min(column + radius, width - 1) {
          sum += values[sampleRow * width + sampleColumn]
          samples += 1
        }
      }
      return sum / max(samples, 1)
    }

    func localMaximumWind(row: Int, column: Int, radius: Int) -> Float {
      var maximum: Float = 0
      for sampleRow in max(row - radius, 0)...min(row + radius, height - 1) {
        for sampleColumn in max(column - radius, 0)...min(column + radius, width - 1) {
          let index = sampleRow * width + sampleColumn
          maximum = max(maximum, hypot(fields.uWind700[index], fields.vWind700[index]))
        }
      }
      return maximum
    }

    func normalized(_ value: Float, lower: Float, upper: Float) -> Float {
      let amount = min(max((value - lower) / max(upper - lower, 0.000_001), 0), 1)
      return amount * amount * (3 - 2 * amount)
    }

    var best: RegionalTropicalCycloneCandidate?
    var bestScore: Float = 0
    let rowStep = max(height / 110, 1)
    let columnStep = max(width / 140, 1)
    for row in stride(from: 2, to: height - 2, by: rowStep) {
      let candidateLatitude = latitude(forRow: row)
      guard (5...32).contains(candidateLatitude) else { continue }
      let latitudeRadians = Float(candidateLatitude * .pi / 180)
      let latitudeDistance = Float(
        self.latitude(forRow: row + 1) - self.latitude(forRow: row - 1)
      ) * 111_320
      for column in stride(from: 2, to: width - 2, by: columnStep) {
        let candidateLongitude = longitude(forColumn: column)
        guard (110...165).contains(candidateLongitude) else { continue }
        let longitudeDistance = Float(
          self.longitude(forColumn: column + 1) - self.longitude(forColumn: column - 1)
        ) * 111_320 * max(cos(latitudeRadians), 0.25)
        guard abs(latitudeDistance) > 1,
              abs(longitudeDistance) > 1 else { continue }

        let west = row * width + column - 1
        let east = row * width + column + 1
        let northOrSouthA = (row - 1) * width + column
        let northOrSouthB = (row + 1) * width + column
        let dvDX = (fields.vWind700[east] - fields.vWind700[west]) / longitudeDistance
        let duDY = (fields.uWind700[northOrSouthB] - fields.uWind700[northOrSouthA]) / latitudeDistance
        let vorticity = dvDX - duDY
        let vorticitySignal = normalized(vorticity, lower: 0.000_012, upper: 0.000_11)
        guard vorticitySignal > 0.04 else { continue }

        let cloudSignal = localMean(totalCloud, row: row, column: column, radius: 4)
        let rainSignal = normalized(
          localMean(precipitationMMH, row: row, column: column, radius: 3),
          lower: 0.4,
          upper: 10
        )
        let humiditySignal = (
          localMean(fields.relativeHumidity700, row: row, column: column, radius: 3)
            + localMean(fields.relativeHumidity500, row: row, column: column, radius: 3)
        ) * 0.5
        let windSignal = normalized(
          localMaximumWind(row: row, column: column, radius: 4),
          lower: 10,
          upper: 36
        )
        let score = vorticitySignal * 0.38
          + cloudSignal * 0.23
          + windSignal * 0.19
          + rainSignal * 0.12
          + humiditySignal * 0.08
        if score > bestScore {
          bestScore = score
          best = RegionalTropicalCycloneCandidate(
            latitude: candidateLatitude,
            longitude: candidateLongitude,
            confidence: min(max(score, 0), 1),
            cyclonicVorticity: vorticity
          )
        }
      }
    }
    guard bestScore >= 0.42 else { return nil }
    return best
  }

  func interpolated(to next: RegionalWeatherFrame, fraction: Float) -> RegionalWeatherFrame {
    let amount = min(max(fraction, 0), 1)
    guard width == next.width,
          height == next.height,
          totalCloud.count == next.totalCloud.count,
          lowCloud.count == next.lowCloud.count,
          middleCloud.count == next.middleCloud.count,
          highCloud.count == next.highCloud.count,
          precipitationMMH.count == next.precipitationMMH.count else {
      return amount < 0.5 ? self : next
    }
    let dateInterval = next.validTime.timeIntervalSince(validTime)
    let interpolatedVerticalFields: RegionalVerticalCloudFields?
    if let verticalCloudFields, let nextFields = next.verticalCloudFields {
      interpolatedVerticalFields = verticalCloudFields.interpolated(to: nextFields, fraction: amount)
    } else {
      interpolatedVerticalFields = amount < 0.5 ? verticalCloudFields : next.verticalCloudFields
    }
    let interpolatedSynopticFields: RegionalSynopticFields?
    if let synopticFields, let nextFields = next.synopticFields {
      interpolatedSynopticFields = synopticFields.interpolated(to: nextFields, fraction: amount)
    } else {
      interpolatedSynopticFields = amount < 0.5 ? synopticFields : next.synopticFields
    }
    let totalCloudResult: [Float]
    let lowCloudResult: [Float]
    let middleCloudResult: [Float]
    let highCloudResult: [Float]
    let precipitationResult: [Float]
    if let currentWind = verticalCloudFields,
       let nextWind = next.verticalCloudFields,
       currentWind.isCompatible(count: width * height),
       nextWind.isCompatible(count: width * height) {
      let currentTotalWind = cloudWeightedWind(currentWind)
      let nextTotalWind = cloudWeightedWind(nextWind)
      totalCloudResult = advectedBlend(
        totalCloud, next.totalCloud,
        currentU: currentTotalWind.u, currentV: currentTotalWind.v,
        nextU: nextTotalWind.u, nextV: nextTotalWind.v,
        amount: amount, interval: dateInterval
      )
      lowCloudResult = advectedBlend(
        lowCloud, next.lowCloud,
        currentU: currentWind.uWind700, currentV: currentWind.vWind700,
        nextU: nextWind.uWind700, nextV: nextWind.vWind700,
        amount: amount, interval: dateInterval
      )
      middleCloudResult = advectedBlend(
        middleCloud, next.middleCloud,
        currentU: currentWind.uWind500, currentV: currentWind.vWind500,
        nextU: nextWind.uWind500, nextV: nextWind.vWind500,
        amount: amount, interval: dateInterval
      )
      highCloudResult = advectedBlend(
        highCloud, next.highCloud,
        currentU: currentWind.uWind300, currentV: currentWind.vWind300,
        nextU: nextWind.uWind300, nextV: nextWind.vWind300,
        amount: amount, interval: dateInterval
      )
      precipitationResult = advectedBlend(
        precipitationMMH, next.precipitationMMH,
        currentU: currentWind.uWind700, currentV: currentWind.vWind700,
        nextU: nextWind.uWind700, nextV: nextWind.vWind700,
        amount: amount, interval: dateInterval
      )
    } else {
      totalCloudResult = blend(totalCloud, next.totalCloud, amount)
      lowCloudResult = blend(lowCloud, next.lowCloud, amount)
      middleCloudResult = blend(middleCloud, next.middleCloud, amount)
      highCloudResult = blend(highCloud, next.highCloud, amount)
      precipitationResult = blend(precipitationMMH, next.precipitationMMH, amount)
    }
    return RegionalWeatherFrame(
      forecastHour: Int(
        (Float(forecastHour) + Float(next.forecastHour - forecastHour) * amount).rounded()
      ),
      validTime: validTime.addingTimeInterval(dateInterval * Double(amount)),
      width: width,
      height: height,
      latitudeFirst: latitudeFirst,
      longitudeFirst: longitudeFirst,
      latitudeLast: latitudeLast,
      longitudeLast: longitudeLast,
      latitudeIncrement: latitudeIncrement,
      longitudeIncrement: longitudeIncrement,
      cloudLayerMode: cloudLayerMode == next.cloudLayerMode ? cloudLayerMode : .totalOnly,
      totalCloud: totalCloudResult,
      lowCloud: lowCloudResult,
      middleCloud: middleCloudResult,
      highCloud: highCloudResult,
      precipitationMMH: precipitationResult,
      verticalCloudFields: interpolatedVerticalFields,
      synopticFields: interpolatedSynopticFields
    )
  }

  private func blend(_ first: [Float], _ second: [Float], _ amount: Float) -> [Float] {
    zip(first, second).map { value, nextValue in
      value + (nextValue - value) * amount
    }
  }

  private func cloudWeightedWind(
    _ fields: RegionalVerticalCloudFields
  ) -> (u: [Float], v: [Float]) {
    let count = width * height
    guard fields.isCompatible(count: count) else {
      return (fields.uWind500, fields.vWind500)
    }
    var u = [Float](repeating: 0, count: count)
    var v = [Float](repeating: 0, count: count)
    for index in 0..<count {
      let lowWeight = max(fields.relativeHumidity700[index] - 0.42, 0) + 0.04
      let middleWeight = max(fields.relativeHumidity500[index] - 0.40, 0) + 0.07
      let highWeight = max(fields.relativeHumidity300[index] - 0.38, 0) + 0.03
      let weight = max(lowWeight + middleWeight + highWeight, 0.001)
      u[index] = (
        fields.uWind700[index] * lowWeight
          + fields.uWind500[index] * middleWeight
          + fields.uWind300[index] * highWeight
      ) / weight
      v[index] = (
        fields.vWind700[index] * lowWeight
          + fields.vWind500[index] * middleWeight
          + fields.vWind300[index] * highWeight
      ) / weight
    }
    return (u, v)
  }

  private func advectedBlend(
    _ first: [Float],
    _ second: [Float],
    currentU: [Float],
    currentV: [Float],
    nextU: [Float],
    nextV: [Float],
    amount: Float,
    interval: TimeInterval
  ) -> [Float] {
    let count = width * height
    guard first.count == count,
          second.count == count,
          currentU.count == count,
          currentV.count == count,
          nextU.count == count,
          nextV.count == count else {
      return blend(first, second, amount)
    }
    let currentSeconds = Float(interval) * amount
    let nextSeconds = -Float(interval) * (1 - amount)
    let latitudeDirection: Float = latitudeLast >= latitudeFirst ? 1 : -1
    let longitudeDirection: Float = longitudeLast >= longitudeFirst ? 1 : -1
    let latitudeStep = max(Float(latitudeIncrement), 0.0001)
    let longitudeStep = max(Float(longitudeIncrement), 0.0001)

    func sample(_ values: [Float], row: Float, column: Float) -> Float {
      let clampedRow = min(max(row, 0), Float(height - 1))
      let clampedColumn = min(max(column, 0), Float(width - 1))
      let row0 = Int(clampedRow.rounded(.down))
      let column0 = Int(clampedColumn.rounded(.down))
      let row1 = min(row0 + 1, height - 1)
      let column1 = min(column0 + 1, width - 1)
      let rowAmount = clampedRow - Float(row0)
      let columnAmount = clampedColumn - Float(column0)
      let top = values[row0 * width + column0]
        + (values[row0 * width + column1] - values[row0 * width + column0]) * columnAmount
      let bottom = values[row1 * width + column0]
        + (values[row1 * width + column1] - values[row1 * width + column0]) * columnAmount
      return top + (bottom - top) * rowAmount
    }

    func advectedSample(
      _ values: [Float],
      uWind: [Float],
      vWind: [Float],
      row: Int,
      column: Int,
      seconds: Float
    ) -> Float {
      func offset(u: Float, v: Float, latitude: Float) -> SIMD2<Float> {
        let metersPerLongitudeDegree = max(111_320 * cos(latitude * .pi / 180), 12_000)
        return SIMD2<Float>(
          -(u * seconds / metersPerLongitudeDegree) / (longitudeStep * longitudeDirection),
          -(v * seconds / 111_320) / (latitudeStep * latitudeDirection)
        )
      }

      let index = row * width + column
      let latitude = Float(self.latitude(forRow: row))
      let initial = offset(u: uWind[index], v: vWind[index], latitude: latitude)
      let midpointRow = Float(row) + initial.y * 0.5
      let midpointColumn = Float(column) + initial.x * 0.5
      let midpointU = sample(uWind, row: midpointRow, column: midpointColumn)
      let midpointV = sample(vWind, row: midpointRow, column: midpointColumn)
      let midpointLatitude = latitude
        + (midpointRow - Float(row)) * latitudeStep * latitudeDirection
      var corrected = offset(u: midpointU, v: midpointV, latitude: midpointLatitude)
      let displacement = hypot(corrected.x, corrected.y)
      let maximumDisplacement: Float = 64
      if displacement > maximumDisplacement {
        corrected *= maximumDisplacement / displacement
      }
      return sample(
        values,
        row: Float(row) + corrected.y,
        column: Float(column) + corrected.x
      )
    }

    var result = [Float](repeating: 0, count: count)
    for row in 0..<height {
      for column in 0..<width {
        let index = row * width + column
        let currentValue = advectedSample(
          first,
          uWind: currentU,
          vWind: currentV,
          row: row,
          column: column,
          seconds: currentSeconds
        )
        let nextValue = advectedSample(
          second,
          uWind: nextU,
          vWind: nextV,
          row: row,
          column: column,
          seconds: nextSeconds
        )
        result[index] = currentValue + (nextValue - currentValue) * amount
      }
    }
    return result
  }
}

struct RegionalWeatherSeries: Equatable {
  var model: RegionalForecastModel
  var sourceText: String
  var runDate: Date
  var cycleHourUTC: Int
  var fetchedAt: Date
  var frames: [RegionalWeatherFrame]
  var totalByteCount: Int
  var byteCountByForecastHour: [Int: Int]
}

struct RegionalWeatherCacheSummary: Equatable, Sendable {
  var forecastHours: Set<Int>
  var totalByteCount: Int
}

struct NOMADSGFSCloudRequest: Hashable {
  var runDate: Date
  var cycleHourUTC: Int
  var forecastHour: Int
  var bounds: NOMADSGFSWindRequest.Bounds

  static func latestLikelyRun(now: Date = Date()) -> NOMADSGFSCloudRequest {
    let windRequest = NOMADSGFSWindRequest.latestLikelyRun(now: now)
    return NOMADSGFSCloudRequest(
      runDate: windRequest.runDate,
      cycleHourUTC: windRequest.cycleHourUTC,
      forecastHour: 0,
      bounds: windRequest.bounds
    )
  }

  func url() -> URL? {
    var components = URLComponents(string: "https://nomads.ncep.noaa.gov/cgi-bin/filter_gfs_0p25.pl")
    components?.queryItems = [
      URLQueryItem(name: "dir", value: directoryPath),
      URLQueryItem(name: "file", value: fileName),
      URLQueryItem(name: "lev_surface", value: "on"),
      URLQueryItem(name: "lev_mean_sea_level", value: "on"),
      URLQueryItem(name: "lev_low_cloud_layer", value: "on"),
      URLQueryItem(name: "lev_middle_cloud_layer", value: "on"),
      URLQueryItem(name: "lev_high_cloud_layer", value: "on"),
      URLQueryItem(name: "lev_entire_atmosphere", value: "on"),
      URLQueryItem(name: "lev_700_mb", value: "on"),
      URLQueryItem(name: "lev_850_mb", value: "on"),
      URLQueryItem(name: "lev_500_mb", value: "on"),
      URLQueryItem(name: "lev_300_mb", value: "on"),
      URLQueryItem(name: "var_PRATE", value: "on"),
      URLQueryItem(name: "var_PRMSL", value: "on"),
      URLQueryItem(name: "var_HGT", value: "on"),
      URLQueryItem(name: "var_LCDC", value: "on"),
      URLQueryItem(name: "var_MCDC", value: "on"),
      URLQueryItem(name: "var_HCDC", value: "on"),
      URLQueryItem(name: "var_TCDC", value: "on"),
      URLQueryItem(name: "var_RH", value: "on"),
      URLQueryItem(name: "var_TMP", value: "on"),
      URLQueryItem(name: "var_UGRD", value: "on"),
      URLQueryItem(name: "var_VGRD", value: "on"),
      URLQueryItem(name: "var_VVEL", value: "on"),
      URLQueryItem(name: "subregion", value: ""),
      URLQueryItem(name: "leftlon", value: Self.format(bounds.leftLongitude)),
      URLQueryItem(name: "rightlon", value: Self.format(bounds.rightLongitude)),
      URLQueryItem(name: "toplat", value: Self.format(bounds.topLatitude)),
      URLQueryItem(name: "bottomlat", value: Self.format(bounds.bottomLatitude))
    ]
    return components?.url
  }

  var directoryPath: String { "/gfs.\(dateString)/\(cycleString)/atmos" }
  var fileName: String { "gfs.t\(cycleString)z.pgrb2.0p25.f\(String(format: "%03d", forecastHour))" }
  var cacheKey: String { "gfs_\(dateString)_\(cycleString)_f\(String(format: "%03d", forecastHour))_clouds_synoptic_v4" }

  private var dateString: String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd"
    return formatter.string(from: runDate)
  }

  private var cycleString: String { String(format: "%02d", cycleHourUTC) }

  private static func format(_ value: Double) -> String {
    value.rounded() == value ? String(Int(value)) : String(format: "%.2f", value)
  }
}

struct NOMADSGFSCloudMetadata: Codable, Equatable, Sendable {
  var sourceURL: URL
  var fileURL: URL
  var byteCount: Int
  var fetchedAt: Date
  var runDate: Date
  var cycleHourUTC: Int
  var forecastHour: Int
  var validTime: Date
}

struct NOMADSGFSCloudManifest: Codable, Equatable, Sendable {
  var fetchedAt: Date
  var runDate: Date
  var cycleHourUTC: Int
  var records: [NOMADSGFSCloudMetadata]
}

enum RegionalWeatherLoadStage: String, Equatable, Sendable {
  case downloading
  case decoding
  case finalizing
}

struct NOMADSGFSCloudProgress: Equatable, Sendable {
  var completed: Int
  var total: Int
  var currentForecastHour: Int?
  var downloadedBytes: Int
  var runDate: Date
  var attempt: Int
  var attemptCount: Int
  var stage: RegionalWeatherLoadStage = .downloading
  var stageCompleted: Int = 0
  var stageTotal: Int = 0

  var fraction: Double {
    switch stage {
    case .downloading:
      total > 0 ? Double(completed) / Double(total) : 0
    case .decoding:
      stageTotal > 0 ? Double(stageCompleted) / Double(stageTotal) : 0
    case .finalizing:
      1
    }
  }
}

enum NOMADSGFSCloudStore {
  static let shortForecastHours = [0, 3, 6, 9, 12, 18, 24]

  static func cachedSummary() -> RegionalWeatherCacheSummary? {
    guard let manifest = cachedManifest() else { return nil }
    return RegionalWeatherCacheSummary(
      forecastHours: Set(manifest.records.map(\.forecastHour)),
      totalByteCount: manifest.records.reduce(0) { $0 + $1.byteCount }
    )
  }

  static func cachedSeries(forecastHours: [Int]? = nil) -> RegionalWeatherSeries? {
    guard let manifest = cachedManifest() else { return nil }
    var selectedManifest = manifest
    if let forecastHours {
      let requested = Set(forecastHours)
      selectedManifest.records = manifest.records.filter { requested.contains($0.forecastHour) }
    }
    return try? NOMADSGFSCloudDecoder().decodeSeries(from: selectedManifest)
  }

  static func fetchLatestAvailableSeries(
    forecastHours: [Int] = shortForecastHours,
    progress: @Sendable (NOMADSGFSCloudProgress) async -> Void = { _ in }
  ) async throws -> RegionalWeatherSeries {
    var lastError: Error?
    let candidates = recentRunCandidates()
    for (attemptIndex, baseRequest) in candidates.enumerated() {
      try Task.checkCancellation()
      do {
        let manifest = try await fetchSeries(
          baseRequest: baseRequest,
          forecastHours: forecastHours,
          attempt: attemptIndex + 1,
          attemptCount: candidates.count,
          progress: progress
        )
        let totalBytes = manifest.records.reduce(0) { $0 + $1.byteCount }
        await progress(NOMADSGFSCloudProgress(
          completed: manifest.records.count,
          total: manifest.records.count,
          currentForecastHour: manifest.records.first?.forecastHour,
          downloadedBytes: totalBytes,
          runDate: manifest.runDate,
          attempt: attemptIndex + 1,
          attemptCount: candidates.count,
          stage: .decoding,
          stageCompleted: 0,
          stageTotal: manifest.records.count
        ))
        let decoder = NOMADSGFSCloudDecoder()
        let decoded = try await decoder.decodeSeries(from: manifest) {
          decodedCount, decodeTotal, forecastHour in
          await progress(NOMADSGFSCloudProgress(
            completed: manifest.records.count,
            total: manifest.records.count,
            currentForecastHour: forecastHour,
            downloadedBytes: totalBytes,
            runDate: manifest.runDate,
            attempt: attemptIndex + 1,
            attemptCount: candidates.count,
            stage: .decoding,
            stageCompleted: decodedCount,
            stageTotal: decodeTotal
          ))
        }
        await progress(NOMADSGFSCloudProgress(
          completed: manifest.records.count,
          total: manifest.records.count,
          currentForecastHour: manifest.records.last?.forecastHour,
          downloadedBytes: totalBytes,
          runDate: manifest.runDate,
          attempt: attemptIndex + 1,
          attemptCount: candidates.count,
          stage: .finalizing,
          stageCompleted: manifest.records.count,
          stageTotal: manifest.records.count
        ))
        return decoded
      } catch is CancellationError {
        throw CancellationError()
      } catch let error as URLError where error.code == .cancelled {
        throw CancellationError()
      } catch {
        lastError = error
      }
    }
    throw lastError ?? NOMADSGFSCloudError.noAvailableRun
  }

  private static func fetchSeries(
    baseRequest: NOMADSGFSCloudRequest,
    forecastHours: [Int],
    attempt: Int,
    attemptCount: Int,
    progress: @Sendable (NOMADSGFSCloudProgress) async -> Void
  ) async throws -> NOMADSGFSCloudManifest {
    var records: [NOMADSGFSCloudMetadata] = []
    var downloadedBytes = 0
    let hours = forecastHours.sorted()

    for (index, forecastHour) in hours.enumerated() {
      try Task.checkCancellation()
      await progress(
        NOMADSGFSCloudProgress(
          completed: index,
          total: hours.count,
          currentForecastHour: forecastHour,
          downloadedBytes: downloadedBytes,
          runDate: baseRequest.runDate,
          attempt: attempt,
          attemptCount: attemptCount
        )
      )
      try Task.checkCancellation()
      let request = NOMADSGFSCloudRequest(
        runDate: baseRequest.runDate,
        cycleHourUTC: baseRequest.cycleHourUTC,
        forecastHour: forecastHour,
        bounds: baseRequest.bounds
      )
      let metadata = try await fetchSubset(for: request)
      try Task.checkCancellation()
      records.append(metadata)
      downloadedBytes += metadata.byteCount
      await progress(
        NOMADSGFSCloudProgress(
          completed: index + 1,
          total: hours.count,
          currentForecastHour: forecastHour,
          downloadedBytes: downloadedBytes,
          runDate: baseRequest.runDate,
          attempt: attempt,
          attemptCount: attemptCount
        )
      )
      try Task.checkCancellation()
    }

    let manifest = NOMADSGFSCloudManifest(
      fetchedAt: Date(),
      runDate: baseRequest.runDate,
      cycleHourUTC: baseRequest.cycleHourUTC,
      records: records
    )
    try saveManifest(manifest)
    pruneObsoleteCache(keeping: Set(records.map(\.fileURL)))
    return manifest
  }

  private static func fetchSubset(for request: NOMADSGFSCloudRequest) async throws -> NOMADSGFSCloudMetadata {
    guard let sourceURL = request.url() else { throw NOMADSGFSCloudError.invalidURL }
    let cacheURL = try cacheDirectory().appendingPathComponent("\(request.cacheKey).grib2")
    if FileManager.default.fileExists(atPath: cacheURL.path),
       let attributes = try? FileManager.default.attributesOfItem(atPath: cacheURL.path),
       let byteCount = attributes[.size] as? Int,
       byteCount > 16 {
      return NOMADSGFSCloudMetadata(
        sourceURL: sourceURL,
        fileURL: cacheURL,
        byteCount: byteCount,
        fetchedAt: Date(),
        runDate: request.runDate,
        cycleHourUTC: request.cycleHourUTC,
        forecastHour: request.forecastHour,
        validTime: validTime(for: request)
      )
    }

    var urlRequest = URLRequest(url: sourceURL)
    urlRequest.timeoutInterval = 30
    urlRequest.cachePolicy = .reloadIgnoringLocalCacheData
    try Task.checkCancellation()
    let (data, response) = try await WeatherDataTransport.data(for: urlRequest)
    try Task.checkCancellation()
    if let response = response as? HTTPURLResponse,
       !(200...299).contains(response.statusCode) {
      throw NOMADSGFSCloudError.badStatus(response.statusCode)
    }
    guard data.starts(with: [0x47, 0x52, 0x49, 0x42]) else {
      throw NOMADSGFSCloudError.unsupportedPayload
    }
    try FileManager.default.createDirectory(at: try cacheDirectory(), withIntermediateDirectories: true)
    try data.write(to: cacheURL, options: [.atomic])
    return NOMADSGFSCloudMetadata(
      sourceURL: sourceURL,
      fileURL: cacheURL,
      byteCount: data.count,
      fetchedAt: Date(),
      runDate: request.runDate,
      cycleHourUTC: request.cycleHourUTC,
      forecastHour: request.forecastHour,
      validTime: validTime(for: request)
    )
  }

  private static func recentRunCandidates(now: Date = Date()) -> [NOMADSGFSCloudRequest] {
    let latest = NOMADSGFSCloudRequest.latestLikelyRun(now: now)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return stride(from: 0, through: 24, by: 6).compactMap { offset in
      guard let runDate = calendar.date(byAdding: .hour, value: -offset, to: latest.runDate) else { return nil }
      return NOMADSGFSCloudRequest(
        runDate: runDate,
        cycleHourUTC: calendar.component(.hour, from: runDate),
        forecastHour: 0,
        bounds: latest.bounds
      )
    }
  }

  private static func validTime(for request: NOMADSGFSCloudRequest) -> Date {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar.date(byAdding: .hour, value: request.forecastHour, to: request.runDate) ?? request.runDate
  }

  private static func cacheDirectory() throws -> URL {
    try FileManager.default
      .url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("ExtremeWeatherRegionalCloudGRIB", isDirectory: true)
  }

  private static func manifestURL() throws -> URL {
    try cacheDirectory().appendingPathComponent("gfs_cloud_manifest_vertical_v3.json")
  }

  private static func saveManifest(_ manifest: NOMADSGFSCloudManifest) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(manifest).write(to: try manifestURL(), options: [.atomic])
  }

  private static func pruneObsoleteCache(keeping activeFiles: Set<URL>) {
    guard let directory = try? cacheDirectory(),
          let files = try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
          ) else { return }

    let expiration = Date().addingTimeInterval(-72 * 60 * 60)
    for file in files where file.pathExtension == "grib2" && !activeFiles.contains(file) {
      guard let values = try? file.resourceValues(forKeys: [.contentModificationDateKey]),
            let modifiedAt = values.contentModificationDate,
            modifiedAt < expiration else { continue }
      try? FileManager.default.removeItem(at: file)
    }
  }

  private static func cachedManifest() -> NOMADSGFSCloudManifest? {
    guard let data = try? Data(contentsOf: try manifestURL()) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard var manifest = try? decoder.decode(NOMADSGFSCloudManifest.self, from: data),
          let directory = try? cacheDirectory() else {
      return nil
    }
    // App data-container paths change after reinstall/upgrade. Keep manifests
    // portable by resolving cached filenames inside the current cache folder.
    manifest.records = manifest.records.map { record in
      var relocated = record
      relocated.fileURL = directory.appendingPathComponent(record.fileURL.lastPathComponent)
      return relocated
    }
    guard manifest.records.allSatisfy({
      FileManager.default.fileExists(atPath: $0.fileURL.path)
    }) else { return nil }
    return manifest
  }
}

private struct DecodedGFSFrame: @unchecked Sendable {
  let frame: RegionalWeatherFrame
  let forecastHour: Int
}

struct NOMADSGFSCloudDecoder {
  func decodeSeries(
    from manifest: NOMADSGFSCloudManifest,
    progress: @Sendable (Int, Int, Int?) async -> Void
  ) async throws -> RegionalWeatherSeries {
    let records = manifest.records.sorted { $0.forecastHour < $1.forecastHour }
    guard !records.isEmpty else { throw NOMADSGFSCloudError.empty }

    let workerCount: Int
    switch ProcessInfo.processInfo.thermalState {
    case .serious, .critical:
      workerCount = 1
    default:
      workerCount = min(2, records.count)
    }

    var frames: [RegionalWeatherFrame] = []
    frames.reserveCapacity(records.count)
    var completed = 0
    try await withThrowingTaskGroup(of: DecodedGFSFrame.self) { group in
      var nextRecordIndex = 0
      for _ in 0..<workerCount {
        let record = records[nextRecordIndex]
        nextRecordIndex += 1
        group.addTask(priority: .userInitiated) {
          try Task.checkCancellation()
          return DecodedGFSFrame(
            frame: try NOMADSGFSCloudDecoder().decodeFrame(record),
            forecastHour: record.forecastHour
          )
        }
      }

      while let decoded = try await group.next() {
        try Task.checkCancellation()
        frames.append(decoded.frame)
        completed += 1
        await progress(completed, records.count, decoded.forecastHour)
        if nextRecordIndex < records.count {
          let record = records[nextRecordIndex]
          nextRecordIndex += 1
          group.addTask(priority: .userInitiated) {
            try Task.checkCancellation()
            return DecodedGFSFrame(
              frame: try NOMADSGFSCloudDecoder().decodeFrame(record),
              forecastHour: record.forecastHour
            )
          }
        }
      }
    }
    frames.sort { $0.forecastHour < $1.forecastHour }
    guard !frames.isEmpty else { throw NOMADSGFSCloudError.empty }
    return makeSeries(from: manifest, frames: frames)
  }

  func decodeSeries(from manifest: NOMADSGFSCloudManifest) throws -> RegionalWeatherSeries {
    let frames = try manifest.records
      .sorted { $0.forecastHour < $1.forecastHour }
      .map(decodeFrame)
    guard !frames.isEmpty else { throw NOMADSGFSCloudError.empty }
    return makeSeries(from: manifest, frames: frames)
  }

  private func makeSeries(
    from manifest: NOMADSGFSCloudManifest,
    frames: [RegionalWeatherFrame]
  ) -> RegionalWeatherSeries {
    return RegionalWeatherSeries(
      model: .gfs,
      sourceText: "NOAA GFS 0.25° / NOMADS",
      runDate: manifest.runDate,
      cycleHourUTC: manifest.cycleHourUTC,
      fetchedAt: manifest.fetchedAt,
      frames: frames,
      totalByteCount: manifest.records.reduce(0) { $0 + $1.byteCount },
      byteCountByForecastHour: Dictionary(
        uniqueKeysWithValues: manifest.records.map { ($0.forecastHour, $0.byteCount) }
      )
    )
  }

  func decodeFrame(_ metadata: NOMADSGFSCloudMetadata) throws -> RegionalWeatherFrame {
    let data = try Data(contentsOf: metadata.fileURL, options: .mappedIfSafe)
    let messages = try GRIB2Message.messages(in: data)
    // The NOMADS subset also contains TCDC on the requested 300/500/700 hPa
    // surfaces. Select the whole-atmosphere product explicitly; otherwise the
    // first match is the 300 hPa field and is incorrectly treated as total cloud.
    guard let totalMessage = messages.first(where: {
      $0.parameterCategory == 6
        && $0.parameterNumber == 1
        && $0.firstSurfaceType == 10
    }) else {
      throw NOMADSGFSCloudError.missingCloudField
    }
    let grid = totalMessage.grid
    let total = try percentValues(totalMessage, data: data)
    let low = try optionalPercentValues(
      messages, category: 6, number: 3, firstSurfaceType: 214, grid: grid, data: data
    ) ?? total
    let middle = try optionalPercentValues(
      messages, category: 6, number: 4, firstSurfaceType: 224, grid: grid, data: data
    ) ?? total
    let high = try optionalPercentValues(
      messages, category: 6, number: 5, firstSurfaceType: 234, grid: grid, data: data
    ) ?? total
    let precipitation: [Float]
    if let message = messages.first(where: { $0.parameterCategory == 1 && $0.parameterNumber == 7 && $0.grid == grid }) {
      precipitation = try message.decodeValues(from: data).map { Float(max(0, $0 * 3_600)) }
    } else {
      precipitation = [Float](repeating: 0, count: total.count)
    }
    let verticalCloudFields = try decodeVerticalCloudFields(
      messages: messages,
      grid: grid,
      data: data,
      expectedCount: total.count
    )
    let synopticFields = try decodeSynopticFields(
      messages: messages,
      grid: grid,
      data: data,
      expectedCount: total.count,
      vertical: verticalCloudFields
    )
    guard total.count == grid.ni * grid.nj,
          low.count == total.count,
          middle.count == total.count,
          high.count == total.count,
          precipitation.count == total.count else {
      throw NOMADSGFSCloudError.incompatibleGrid
    }
    return RegionalWeatherFrame(
      forecastHour: metadata.forecastHour,
      validTime: metadata.validTime,
      width: grid.ni,
      height: grid.nj,
      latitudeFirst: grid.latitudeFirst,
      longitudeFirst: grid.longitudeFirst,
      latitudeLast: grid.latitudeLast,
      longitudeLast: grid.longitudeLast,
      latitudeIncrement: grid.latitudeIncrement,
      longitudeIncrement: grid.longitudeIncrement,
      cloudLayerMode: .threeLayer,
      totalCloud: total,
      lowCloud: low,
      middleCloud: middle,
      highCloud: high,
      precipitationMMH: precipitation,
      verticalCloudFields: verticalCloudFields,
      synopticFields: synopticFields
    )
  }

  private func decodeSynopticFields(
    messages: [GRIB2Message],
    grid: GRIB2Grid,
    data: Data,
    expectedCount: Int,
    vertical: RegionalVerticalCloudFields?
  ) throws -> RegionalSynopticFields {
    func values(
      category: Int,
      number: Int,
      surfaceType: Int,
      surfaceValue: Int? = nil
    ) throws -> [Float]? {
      guard let message = messages.first(where: {
        $0.parameterCategory == category
          && $0.parameterNumber == number
          && $0.firstSurfaceType == surfaceType
          && (surfaceValue == nil || $0.firstSurfaceValue == surfaceValue)
          && $0.grid == grid
      }) else { return nil }
      let decoded = try message.decodeValues(from: data).map(Float.init)
      return decoded.count == expectedCount ? decoded : nil
    }
    let pressurePa = try values(category: 3, number: 1, surfaceType: 101)
    return RegionalSynopticFields(
      meanSeaLevelPressureHPa: pressurePa?.map { $0 / 100 },
      geopotentialHeight500M: try values(category: 3, number: 5, surfaceType: 100, surfaceValue: 50_000),
      temperature850K: try values(category: 0, number: 0, surfaceType: 100, surfaceValue: 85_000),
      relativeHumidity700: vertical?.relativeHumidity700,
      uWind300: vertical?.uWind300,
      vWind300: vertical?.vWind300,
      verticalVelocity500: vertical?.verticalVelocity500
    )
  }

  private func decodeVerticalCloudFields(
    messages: [GRIB2Message],
    grid: GRIB2Grid,
    data: Data,
    expectedCount: Int
  ) throws -> RegionalVerticalCloudFields? {
    func values(category: Int, number: Int, pressureHPa: Int) throws -> [Float]? {
      guard let message = messages.first(where: {
        $0.parameterCategory == category
          && $0.parameterNumber == number
          && $0.firstSurfaceType == 100
          && $0.firstSurfaceValue == pressureHPa * 100
          && $0.grid == grid
      }) else {
        return nil
      }
      let decoded = try message.decodeValues(from: data).map(Float.init)
      return decoded.count == expectedCount ? decoded : nil
    }

    guard let cloudCover700Raw = try values(category: 6, number: 1, pressureHPa: 700),
          let cloudCover500Raw = try values(category: 6, number: 1, pressureHPa: 500),
          let cloudCover300Raw = try values(category: 6, number: 1, pressureHPa: 300),
          let humidity700Raw = try values(category: 1, number: 1, pressureHPa: 700),
          let humidity500Raw = try values(category: 1, number: 1, pressureHPa: 500),
          let humidity300Raw = try values(category: 1, number: 1, pressureHPa: 300),
          let verticalVelocity700 = try values(category: 2, number: 8, pressureHPa: 700),
          let verticalVelocity500 = try values(category: 2, number: 8, pressureHPa: 500),
          let verticalVelocity300 = try values(category: 2, number: 8, pressureHPa: 300),
          let uWind700 = try values(category: 2, number: 2, pressureHPa: 700),
          let uWind500 = try values(category: 2, number: 2, pressureHPa: 500),
          let uWind300 = try values(category: 2, number: 2, pressureHPa: 300),
          let vWind700 = try values(category: 2, number: 3, pressureHPa: 700),
          let vWind500 = try values(category: 2, number: 3, pressureHPa: 500),
          let vWind300 = try values(category: 2, number: 3, pressureHPa: 300),
          let temperature700 = try values(category: 0, number: 0, pressureHPa: 700),
          let temperature500 = try values(category: 0, number: 0, pressureHPa: 500),
          let temperature300 = try values(category: 0, number: 0, pressureHPa: 300) else {
      return nil
    }

    func normalizedHumidity(_ values: [Float]) -> [Float] {
      values.map { min(max($0 / 100, 0), 1) }
    }
    return RegionalVerticalCloudFields(
      cloudCover700: normalizedHumidity(cloudCover700Raw),
      cloudCover500: normalizedHumidity(cloudCover500Raw),
      cloudCover300: normalizedHumidity(cloudCover300Raw),
      relativeHumidity700: normalizedHumidity(humidity700Raw),
      relativeHumidity500: normalizedHumidity(humidity500Raw),
      relativeHumidity300: normalizedHumidity(humidity300Raw),
      verticalVelocity700: verticalVelocity700,
      verticalVelocity500: verticalVelocity500,
      verticalVelocity300: verticalVelocity300,
      uWind700: uWind700,
      uWind500: uWind500,
      uWind300: uWind300,
      vWind700: vWind700,
      vWind500: vWind500,
      vWind300: vWind300,
      temperature700: temperature700,
      temperature500: temperature500,
      temperature300: temperature300
    )
  }

  private func optionalPercentValues(
    _ messages: [GRIB2Message],
    category: Int,
    number: Int,
    firstSurfaceType: Int,
    grid: GRIB2Grid,
    data: Data
  ) throws -> [Float]? {
    guard let message = messages.first(where: {
      $0.parameterCategory == category
        && $0.parameterNumber == number
        && $0.firstSurfaceType == firstSurfaceType
        && $0.grid == grid
    }) else { return nil }
    return try percentValues(message, data: data)
  }

  private func percentValues(_ message: GRIB2Message, data: Data) throws -> [Float] {
    try message.decodeValues(from: data).map { Float(min(max($0 / 100, 0), 1)) }
  }
}

enum NOMADSGFSCloudError: LocalizedError {
  case invalidURL
  case badStatus(Int)
  case unsupportedPayload
  case noAvailableRun
  case empty
  case missingCloudField
  case incompatibleGrid

  var errorDescription: String? {
    switch self {
    case .invalidURL:
      return "NOMADS GFS雲量URLを作成できませんでした。"
    case .badStatus(let status):
      return "NOMADS GFS雲量取得に失敗しました。HTTP \(status)"
    case .unsupportedPayload:
      return "NOMADSからGRIB2以外の応答が返りました。"
    case .noAvailableRun:
      return "利用可能なGFSランを見つけられませんでした。"
    case .empty:
      return "GFS雲量時系列が空でした。"
    case .missingCloudField:
      return "GFS全雲量フィールドがありません。"
    case .incompatibleGrid:
      return "GFS雲量・降水格子が一致しません。"
    }
  }
}
