import Foundation

struct NOMADSGFSWindMetadata: Codable, Equatable {
  var sourceURL: URL
  var fileURL: URL
  var byteCount: Int
  var fetchedAt: Date
  var runDate: Date
  var cycleHourUTC: Int
  var forecastHour: Int
  var validTime: Date?
  var isLikelyGRIB2: Bool
}

struct NOMADSGFSWindSeriesManifest: Codable, Equatable {
  var fetchedAt: Date
  var runDate: Date
  var cycleHourUTC: Int
  var records: [NOMADSGFSWindMetadata]

  var totalByteCount: Int {
    records.reduce(0) { $0 + $1.byteCount }
  }

  var forecastHourRangeText: String {
    guard let first = records.first?.forecastHour,
          let last = records.last?.forecastHour else {
      return "--"
    }
    return "+\(first)h〜+\(last)h"
  }
}

struct NOMADSGFSWindSeriesProgress: Equatable {
  var completed: Int
  var total: Int
  var currentForecastHour: Int?
  var downloadedBytes: Int

  var fraction: Double {
    guard total > 0 else {
      return 0
    }
    return Double(completed) / Double(total)
  }
}

enum NOMADSGFSWindStore {
  static let shortForecastHours = Array(stride(from: 0, through: 24, by: 3))
  static let twoWeekForecastHours = Array(stride(from: 0, through: 384, by: 3))

  static func fetchLatestSubset() async throws -> NOMADSGFSWindMetadata {
    let windRequest = NOMADSGFSWindRequest.latestLikelyRun()
    return try await fetchSubset(for: windRequest)
  }

  static func fetchLatestSeries(
    forecastHours: [Int] = shortForecastHours,
    progress: @Sendable (NOMADSGFSWindSeriesProgress) async -> Void = { _ in }
  ) async throws -> NOMADSGFSWindSeriesManifest {
    try await fetchSeries(baseRequest: NOMADSGFSWindRequest.latestLikelyRun(), forecastHours: forecastHours, progress: progress)
  }

  static func fetchLatestAvailableSeries(
    forecastHours: [Int] = shortForecastHours,
    progress: @Sendable (NOMADSGFSWindSeriesProgress) async -> Void = { _ in }
  ) async throws -> NOMADSGFSWindSeriesManifest {
    var lastError: Error?
    for baseRequest in recentRunCandidates() {
      try Task.checkCancellation()
      do {
        return try await fetchSeries(baseRequest: baseRequest, forecastHours: forecastHours, progress: progress)
      } catch is CancellationError {
        throw CancellationError()
      } catch let error as URLError where error.code == .cancelled {
        throw CancellationError()
      } catch {
        lastError = error
      }
    }
    throw lastError ?? NOMADSGFSWindStoreError.noAvailableRun
  }

  private static func fetchSeries(
    baseRequest: NOMADSGFSWindRequest,
    forecastHours: [Int],
    progress: @Sendable (NOMADSGFSWindSeriesProgress) async -> Void
  ) async throws -> NOMADSGFSWindSeriesManifest {
    var records: [NOMADSGFSWindMetadata] = []
    var downloadedBytes = 0
    let hours = forecastHours.sorted()

    for (index, forecastHour) in hours.enumerated() {
      try Task.checkCancellation()
      await progress(
        NOMADSGFSWindSeriesProgress(
          completed: index,
          total: hours.count,
          currentForecastHour: forecastHour,
          downloadedBytes: downloadedBytes
        )
      )
      try Task.checkCancellation()
      let request = NOMADSGFSWindRequest(
        runDate: baseRequest.runDate,
        cycleHourUTC: baseRequest.cycleHourUTC,
        forecastHour: forecastHour,
        bounds: baseRequest.bounds
      )
      let metadata = try await fetchSubset(for: request, persistLatest: index == 0)
      try Task.checkCancellation()
      records.append(metadata)
      downloadedBytes += metadata.byteCount
      await progress(
        NOMADSGFSWindSeriesProgress(
          completed: index + 1,
          total: hours.count,
          currentForecastHour: forecastHour,
          downloadedBytes: downloadedBytes
        )
      )
      try Task.checkCancellation()
    }

    let manifest = NOMADSGFSWindSeriesManifest(
      fetchedAt: Date(),
      runDate: baseRequest.runDate,
      cycleHourUTC: baseRequest.cycleHourUTC,
      records: records
    )
    try saveSeriesManifest(manifest)
    return manifest
  }

  private static func recentRunCandidates(now: Date = Date()) -> [NOMADSGFSWindRequest] {
    let latest = NOMADSGFSWindRequest.latestLikelyRun(now: now)
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return stride(from: 0, through: 30, by: 6).compactMap { offset in
      guard let runDate = calendar.date(byAdding: .hour, value: -offset, to: latest.runDate) else {
        return nil
      }
      let hour = calendar.component(.hour, from: runDate)
      return NOMADSGFSWindRequest(
        runDate: runDate,
        cycleHourUTC: hour,
        forecastHour: 0,
        bounds: latest.bounds
      )
    }
  }

  static func fetchSubset(for windRequest: NOMADSGFSWindRequest, persistLatest: Bool = true) async throws -> NOMADSGFSWindMetadata {
    guard let url = windRequest.url() else {
      throw NOMADSGFSWindStoreError.invalidURL
    }

    var request = URLRequest(url: url)
    request.timeoutInterval = 30
    request.cachePolicy = .reloadIgnoringLocalCacheData

    try Task.checkCancellation()
    let (data, response) = try await WeatherDataTransport.data(for: request)
    try Task.checkCancellation()
    if let httpResponse = response as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
      throw NOMADSGFSWindStoreError.badStatus(httpResponse.statusCode)
    }

    guard data.isLikelyGRIB2 else {
      throw NOMADSGFSWindStoreError.unsupportedPayload(data.previewText)
    }

    let directory = try cacheDirectory()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let gribURL = directory.appendingPathComponent("\(windRequest.cacheKey).grib2")
    try data.write(to: gribURL, options: [.atomic])

    let metadata = NOMADSGFSWindMetadata(
      sourceURL: url,
      fileURL: gribURL,
      byteCount: data.count,
      fetchedAt: Date(),
      runDate: windRequest.runDate,
      cycleHourUTC: windRequest.cycleHourUTC,
      forecastHour: windRequest.forecastHour,
      validTime: validTime(for: windRequest),
      isLikelyGRIB2: data.isLikelyGRIB2
    )

    if persistLatest {
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      let metadataData = try encoder.encode(metadata)
      try metadataData.write(to: metadataURL(), options: [.atomic])
    }

    return metadata
  }

  static func cachedMetadata() -> NOMADSGFSWindMetadata? {
    guard let data = try? Data(contentsOf: metadataURL()) else {
      return nil
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let metadata = try? decoder.decode(NOMADSGFSWindMetadata.self, from: data),
          FileManager.default.fileExists(atPath: metadata.fileURL.path) else {
      return nil
    }
    return metadata
  }

  static func cachedSeriesManifest(minimumForecastHour: Int? = nil) -> NOMADSGFSWindSeriesManifest? {
    guard let data = try? Data(contentsOf: seriesManifestURL()) else {
      return nil
    }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let manifest = try? decoder.decode(NOMADSGFSWindSeriesManifest.self, from: data),
          !manifest.records.isEmpty,
          manifest.records.allSatisfy({ FileManager.default.fileExists(atPath: $0.fileURL.path) }) else {
      return nil
    }
    if let minimumForecastHour,
       (manifest.records.map(\.forecastHour).max() ?? 0) < minimumForecastHour {
      return nil
    }
    return manifest
  }

  static func clearCache() throws {
    let directory = try cacheDirectory()
    guard FileManager.default.fileExists(atPath: directory.path) else {
      return
    }
    try FileManager.default.removeItem(at: directory)
  }

  private static func cacheDirectory() throws -> URL {
    try FileManager.default
      .url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("ExtremeWeatherWindGRIB", isDirectory: true)
  }

  private static func metadataURL() -> URL {
    do {
      return try cacheDirectory().appendingPathComponent("gfs_wind_latest.json")
    } catch {
      return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("gfs_wind_latest.json")
    }
  }

  private static func seriesManifestURL() -> URL {
    do {
      return try cacheDirectory().appendingPathComponent("gfs_wind_series_manifest.json")
    } catch {
      return URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("gfs_wind_series_manifest.json")
    }
  }

  private static func saveSeriesManifest(_ manifest: NOMADSGFSWindSeriesManifest) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let data = try encoder.encode(manifest)
    try data.write(to: seriesManifestURL(), options: [.atomic])
  }

  private static func validTime(for windRequest: NOMADSGFSWindRequest) -> Date? {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar.date(byAdding: .hour, value: windRequest.forecastHour, to: windRequest.runDate)
  }
}

enum NOMADSGFSWindStoreError: LocalizedError {
  case invalidURL
  case badStatus(Int)
  case unsupportedPayload(String)
  case noAvailableRun

  var errorDescription: String? {
    switch self {
    case .invalidURL:
      return "NOMADS GFSのURLを作成できませんでした。"
    case .badStatus(let status):
      return "NOMADS GFSの取得に失敗しました。HTTP \(status)"
    case .unsupportedPayload(let preview):
      if preview.isEmpty {
        return "NOMADS GFSからGRIB2ではないデータが返りました。"
      }
      return "NOMADS GFSからGRIB2ではないデータが返りました: \(preview)"
    case .noAvailableRun:
      return "利用可能なNOMADS GFSサイクルを見つけられませんでした。"
    }
  }
}

private extension Data {
  var isLikelyGRIB2: Bool {
    starts(with: [0x47, 0x52, 0x49, 0x42])
  }

  var previewText: String {
    let prefix = self.prefix(160)
    let text = String(decoding: prefix, as: UTF8.self)
      .replacingOccurrences(of: "\n", with: " ")
      .replacingOccurrences(of: "\r", with: " ")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    return text
  }
}
