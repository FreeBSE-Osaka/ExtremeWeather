import Foundation

struct WindVectorPoint: Identifiable, Hashable {
  var id: String { String(format: "%.1f-%.1f", latitude, longitude) }
  var latitude: Double
  var longitude: Double
  var speedMS: Double
  var directionDegrees: Double
  var pressureHPa: Double? = nil
  var precipitationMMH: Double? = nil

  var flowToDegrees: Double {
    (directionDegrees + 180).truncatingRemainder(dividingBy: 360)
  }
}

struct WindFieldSnapshot: Hashable {
  var model: WindModel
  var sourceText: String?
  var validTime: Date?
  var fetchedAt: Date
  var points: [WindVectorPoint]
  var frames: [WindFieldFrame] = []

  var maxSpeed: Double {
    frames.flatMap(\.points).map(\.speedMS).max() ?? points.map(\.speedMS).max() ?? 0
  }

  var maxPrecipitation: Double {
    frames.flatMap(\.points).compactMap(\.precipitationMMH).max() ?? points.compactMap(\.precipitationMMH).max() ?? 0
  }

  func frame(at index: Int) -> WindFieldFrame {
    guard !frames.isEmpty else {
      return WindFieldFrame(validTime: validTime, points: points)
    }
    return frames[min(max(index, 0), frames.count - 1)]
  }
}

struct WindFieldFrame: Hashable {
  var validTime: Date?
  var points: [WindVectorPoint]
  var provenance: WindFrameProvenance = .native

  var maxSpeed: Double {
    points.map(\.speedMS).max() ?? 0
  }

  var maxPrecipitation: Double {
    points.compactMap(\.precipitationMMH).max() ?? 0
  }
}

enum WindFrameProvenance: Hashable {
  case native
  case interpolated
  case previousFrameFallback
  case nextFrameFallback

  var statusText: String? {
    switch self {
    case .native:
      nil
    case .interpolated:
      "前後時刻から補間"
    case .previousFrameFallback:
      "前時刻を代用"
    case .nextFrameFallback:
      "次時刻を代用"
    }
  }
}

enum WindModel: String, CaseIterable, Identifiable {
  case gfs
  case ecmwf

  var id: String { rawValue }

  var title: String {
    switch self {
    case .gfs: "GFS"
    case .ecmwf: "ECMWF"
    }
  }

  var apiModel: String {
    switch self {
    case .gfs: "gfs_global"
    case .ecmwf: "ecmwf_ifs025"
    }
  }

  var sourceText: String {
    switch self {
    case .gfs: "NOMADS / NOAA GFS 0.25°"
    case .ecmwf: "Open-Meteo / ECMWF IFS"
    }
  }
}

struct WindFieldClient {
  var fetchSnapshot: @Sendable (WindModel) async throws -> WindFieldSnapshot

  static let appDefault = WindFieldClient { model in
    if ProcessInfo.processInfo.arguments.contains("--preview-wind") {
      return try await preview.fetchSnapshot(model)
    }
    return try await live.fetchSnapshot(model)
  }

  static let live = WindFieldClient { model in
    if model == .gfs {
      do {
        return try await NOMADSGFSWindFieldClient().fetch()
      } catch is CancellationError {
        throw CancellationError()
      } catch let error as URLError where error.code == .cancelled {
        throw CancellationError()
      } catch {
        return try await OpenMeteoWindFieldClient(model: model).fetch()
      }
    }
    return try await OpenMeteoWindFieldClient(model: model).fetch()
  }

  static let preview = WindFieldClient { model in
    let now = Date()
    let sourceFrames = stride(from: 0, through: 14 * 24, by: 6).map { hour in
      WindFieldFrame(
        validTime: Calendar.current.date(byAdding: .hour, value: hour, to: now),
        points: samplePoints(model: model, hourOffset: hour)
      )
    }
    let frames = WindTemporalInterpolator.hourlyFrames(from: sourceFrames)
    return WindFieldSnapshot(model: model, sourceText: "Preview", validTime: now, fetchedAt: now, points: frames[0].points, frames: frames)
  }

  private static func samplePoints(model: WindModel, hourOffset: Int = 0) -> [WindVectorPoint] {
    var points: [WindVectorPoint] = []
    for latitude in stride(from: 12.0, through: 46.0, by: 5.5) {
      for longitude in stride(from: 118.0, through: 156.0, by: 6.0) {
        let speed = 4 + abs(sin(latitude / 6) * 8) + abs(cos(longitude / 9) * 5)
        let direction = (model == .gfs ? 245 + latitude / 8 : 225 + longitude / 12) + Double(hourOffset) * 0.7
        let pressure = 1012 - sin((longitude + Double(hourOffset)) / 10) * 6 - cos(latitude / 8) * 4
        let precipitation = max(0, sin((latitude + Double(hourOffset) / 6) / 4) * cos(longitude / 7) * 9)
        points.append(WindVectorPoint(latitude: latitude, longitude: longitude, speedMS: speed, directionDegrees: direction, pressureHPa: pressure, precipitationMMH: precipitation))
      }
    }
    return points
  }
}

private struct NOMADSGFSWindFieldClient {
  func fetch() async throws -> WindFieldSnapshot {
    let manifest: NOMADSGFSWindSeriesManifest
    if let cached = NOMADSGFSWindStore.cachedSeriesManifest(minimumForecastHour: 240), !cached.records.isEmpty {
      manifest = cached
    } else {
      throw WindFieldError.insufficientForecastRange
    }
    return try NOMADSGFSWindDecoder(downsampleStep: 4).decodeSnapshot(from: manifest)
  }
}

private struct OpenMeteoWindFieldClient {
  var model: WindModel

  func fetch() async throws -> WindFieldSnapshot {
    let coordinates = gridCoordinates
    let decoded = try await fetchPoints(coordinates: coordinates)

    guard !decoded.isEmpty else {
      throw WindFieldError.empty
    }

    return try makeSnapshot(from: decoded)
  }

  private func fetchPoints(coordinates: [(latitude: Double, longitude: Double)]) async throws -> [OpenMeteoWindPoint] {
    let chunkSize = 48
    let chunks = stride(from: 0, to: coordinates.count, by: chunkSize).map { startIndex in
      let endIndex = min(startIndex + chunkSize, coordinates.count)
      return Array(coordinates[startIndex..<endIndex])
    }
    let maximumConcurrentRequests = 3
    var results: [(Int, [OpenMeteoWindPoint])] = []
    results.reserveCapacity(chunks.count)
    for batchStart in stride(from: 0, to: chunks.count, by: maximumConcurrentRequests) {
      try Task.checkCancellation()
      let batchEnd = min(batchStart + maximumConcurrentRequests, chunks.count)
      let batchResults = try await withThrowingTaskGroup(of: (Int, [OpenMeteoWindPoint]).self) { group in
        for index in batchStart..<batchEnd {
          let chunk = chunks[index]
          group.addTask {
            try Task.checkCancellation()
            return (index, try await fetchChunk(coordinates: chunk))
          }
        }
        var completed: [(Int, [OpenMeteoWindPoint])] = []
        for try await result in group {
          try Task.checkCancellation()
          completed.append(result)
        }
        return completed
      }
      results.append(contentsOf: batchResults)
    }
    return results
      .sorted { $0.0 < $1.0 }
      .flatMap(\.1)
  }

  private func fetchChunk(coordinates: [(latitude: Double, longitude: Double)]) async throws -> [OpenMeteoWindPoint] {
    var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")!
    components.queryItems = [
      URLQueryItem(name: "latitude", value: coordinates.map { Self.format($0.latitude) }.joined(separator: ",")),
      URLQueryItem(name: "longitude", value: coordinates.map { Self.format($0.longitude) }.joined(separator: ",")),
      URLQueryItem(name: "hourly", value: "wind_speed_10m,wind_direction_10m,pressure_msl,precipitation"),
      URLQueryItem(name: "wind_speed_unit", value: "ms"),
      URLQueryItem(name: "forecast_days", value: "14"),
      URLQueryItem(name: "cell_selection", value: "nearest"),
      URLQueryItem(name: "models", value: model.apiModel)
    ]

    guard let url = components.url else {
      throw WindFieldError.invalidURL
    }

    var request = URLRequest(url: url)
    request.timeoutInterval = 15
    request.cachePolicy = .reloadRevalidatingCacheData

    try Task.checkCancellation()
    let (data, response) = try await WeatherDataTransport.data(for: request)
    try Task.checkCancellation()
    if let httpResponse = response as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
      throw WindFieldError.badStatus(httpResponse.statusCode)
    }

    let decoder = JSONDecoder()
    return try decoder.decode([OpenMeteoWindPoint].self, from: data)
  }

  private func makeSnapshot(from decoded: [OpenMeteoWindPoint]) throws -> WindFieldSnapshot {
    let points = decoded.compactMap { item -> WindVectorPoint? in
      guard let speed = item.hourly.windSpeed10m.first,
            let direction = item.hourly.windDirection10m.first else {
        return nil
      }
      return WindVectorPoint(
        latitude: item.latitude,
        longitude: item.longitude,
        speedMS: speed,
        directionDegrees: direction,
        pressureHPa: item.hourly.pressureMSL.first,
        precipitationMMH: item.hourly.precipitation.first
      )
    }

    guard !points.isEmpty else {
      throw WindFieldError.empty
    }

    let times = decoded.first?.hourly.time.compactMap(Self.parseDate) ?? []
    let frameCount = min(
      times.count,
      decoded.map { min($0.hourly.windSpeed10m.count, $0.hourly.windDirection10m.count) }.min() ?? 0
    )
    let frames = stride(from: 0, to: frameCount, by: 1).map { index in
      WindFieldFrame(
        validTime: times[index],
        points: decoded.compactMap { item -> WindVectorPoint? in
          guard index < item.hourly.windSpeed10m.count,
                index < item.hourly.windDirection10m.count else {
            return nil
          }
          return WindVectorPoint(
            latitude: item.latitude,
            longitude: item.longitude,
            speedMS: item.hourly.windSpeed10m[index],
            directionDegrees: item.hourly.windDirection10m[index],
            pressureHPa: item.hourly.pressureMSL[safe: index],
            precipitationMMH: item.hourly.precipitation[safe: index]
          )
        }
      )
    }

    guard let firstFrame = frames.first else {
      throw WindFieldError.empty
    }

    return WindFieldSnapshot(
      model: model,
      sourceText: model == .gfs ? "Open-Meteo / NOAA GFS" : "Open-Meteo / ECMWF IFS",
      validTime: firstFrame.validTime,
      fetchedAt: Date(),
      points: firstFrame.points,
      frames: frames
    )
  }

  private var gridLatitudes: [Double] {
    Array(stride(from: 10.0, through: 50.0, by: 2.5))
  }

  private var gridLongitudes: [Double] {
    Array(stride(from: 114.0, through: 164.0, by: 2.5))
  }

  private var gridCoordinates: [(latitude: Double, longitude: Double)] {
    gridLatitudes.flatMap { latitude in
      gridLongitudes.map { longitude in
        (latitude: latitude, longitude: longitude)
      }
    }
  }

  private static func format(_ value: Double) -> String {
    String(format: "%.1f", value)
  }

  private static func parseDate(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime]
    if let date = formatter.date(from: value + ":00Z") {
      return date
    }
    let fallback = DateFormatter()
    fallback.locale = Locale(identifier: "en_US_POSIX")
    fallback.timeZone = TimeZone(secondsFromGMT: 0)
    fallback.dateFormat = "yyyy-MM-dd'T'HH:mm"
    return fallback.date(from: value)
  }
}

enum WindTemporalInterpolator {
  static func hourlyFrames(from inputFrames: [WindFieldFrame]) -> [WindFieldFrame] {
    let frames = inputFrames.sorted {
      ($0.validTime ?? .distantPast) < ($1.validTime ?? .distantPast)
    }
    guard frames.count > 1 else {
      return frames
    }

    var output: [WindFieldFrame] = []
    for index in 0..<(frames.count - 1) {
      let current = frames[index]
      let next = frames[index + 1]
      output.append(current)
      guard let currentTime = current.validTime,
            let nextTime = next.validTime else {
        continue
      }
      let interval = nextTime.timeIntervalSince(currentTime)
      let wholeHours = Int((interval / 3_600).rounded())
      guard wholeHours > 1, wholeHours <= 6 else {
        continue
      }
      let nextByID = Dictionary(uniqueKeysWithValues: next.points.map { ($0.id, $0) })
      for hour in 1..<wholeHours {
        let ratio = Double(hour) / Double(wholeHours)
        let points = current.points.compactMap { point -> WindVectorPoint? in
          guard let nextPoint = nextByID[point.id] else {
            return nil
          }
          return interpolate(point, nextPoint, ratio: ratio)
        }
        guard !points.isEmpty else {
          continue
        }
        output.append(
          WindFieldFrame(
            validTime: currentTime.addingTimeInterval(Double(hour) * 3_600),
            points: points,
            provenance: .interpolated
          )
        )
      }
    }
    if let last = frames.last {
      output.append(last)
    }
    return output
  }

  private static func interpolate(_ lhs: WindVectorPoint, _ rhs: WindVectorPoint, ratio: Double) -> WindVectorPoint {
    let lhsVector = vectorComponents(lhs)
    let rhsVector = vectorComponents(rhs)
    let east = blend(lhsVector.east, rhsVector.east, ratio: ratio)
    let north = blend(lhsVector.north, rhsVector.north, ratio: ratio)
    let speed = hypot(east, north)
    let flowTo = normalizedDegrees(atan2(east, north) * 180 / .pi)
    return WindVectorPoint(
      latitude: blend(lhs.latitude, rhs.latitude, ratio: ratio),
      longitude: blend(lhs.longitude, rhs.longitude, ratio: ratio),
      speedMS: speed,
      directionDegrees: normalizedDegrees(flowTo + 180),
      pressureHPa: blend(lhs.pressureHPa, rhs.pressureHPa, ratio: ratio),
      precipitationMMH: blend(lhs.precipitationMMH, rhs.precipitationMMH, ratio: ratio)
    )
  }

  private static func vectorComponents(_ point: WindVectorPoint) -> (east: Double, north: Double) {
    let radians = point.flowToDegrees * .pi / 180
    return (east: point.speedMS * sin(radians), north: point.speedMS * cos(radians))
  }

  private static func blend(_ lhs: Double, _ rhs: Double, ratio: Double) -> Double {
    lhs + (rhs - lhs) * ratio
  }

  private static func blend(_ lhs: Double?, _ rhs: Double?, ratio: Double) -> Double? {
    switch (lhs, rhs) {
    case let (.some(lhs), .some(rhs)):
      blend(lhs, rhs, ratio: ratio)
    case let (.some(value), .none):
      value
    case let (.none, .some(value)):
      value
    case (.none, .none):
      nil
    }
  }

  private static func normalizedDegrees(_ value: Double) -> Double {
    let wrapped = value.truncatingRemainder(dividingBy: 360)
    return wrapped < 0 ? wrapped + 360 : wrapped
  }
}

private struct OpenMeteoWindPoint: Decodable, Sendable {
  var latitude: Double
  var longitude: Double
  var hourly: Hourly

  struct Hourly: Decodable, Sendable {
    var time: [String]
    var windSpeed10m: [Double]
    var windDirection10m: [Double]
    var pressureMSL: [Double]
    var precipitation: [Double]

    enum CodingKeys: String, CodingKey {
      case time
      case windSpeed10m = "wind_speed_10m"
      case windDirection10m = "wind_direction_10m"
      case pressureMSL = "pressure_msl"
      case precipitation
    }
  }
}

private extension Array {
  subscript(safe index: Int) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}

enum WindFieldError: LocalizedError {
  case invalidURL
  case badStatus(Int)
  case empty
  case insufficientForecastRange

  var errorDescription: String? {
    switch self {
    case .invalidURL:
      "風データのURLを作成できませんでした。"
    case .badStatus(let status):
      "風データ取得に失敗しました。HTTP \(status)"
    case .empty:
      "風データが空でした。"
    case .insufficientForecastRange:
      "長期GFS GRIBキャッシュがまだありません。"
    }
  }
}
