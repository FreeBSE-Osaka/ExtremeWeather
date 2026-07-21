import Foundation

struct AIFSOpenDataProgress: Equatable, Sendable {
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

private struct AIFSIndexRecord: Decodable, Sendable {
  var param: String
  var offset: Int
  var length: Int

  private enum CodingKeys: String, CodingKey {
    case param
    case offset = "_offset"
    case length = "_length"
  }
}

private struct AIFSFrameRecord: Codable, Equatable, Sendable {
  var forecastHour: Int
  var validTime: Date
  var cloudFileURL: URL
  var byteCount: Int
}

private struct AIFSManifest: Codable, Equatable, Sendable {
  var runDate: Date
  var fetchedAt: Date
  var records: [AIFSFrameRecord]
}

private struct AIFSRequest: Sendable {
  var runDate: Date
  var forecastHour: Int

  var indexURL: URL? { URL(string: baseURL + ".index") }
  var gribURL: URL? { URL(string: baseURL + ".grib2") }
  var cacheName: String { "aifs_\(date)_\(cycle)_f\(String(format: "%03d", forecastHour))_tcc.grib2" }

  private var baseURL: String {
    let stamp = "\(date)\(cycle)0000"
    return "https://data.ecmwf.int/forecasts/\(date)/\(cycle)z/aifs-single/0p25/oper/\(stamp)-\(forecastHour)h-oper-fc"
  }

  private var date: String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd"
    return formatter.string(from: runDate)
  }

  private var cycle: String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return String(format: "%02d", calendar.component(.hour, from: runDate))
  }
}

enum AIFSOpenDataCloudStore {
  private struct DecodedFrame: @unchecked Sendable {
    let frame: RegionalWeatherFrame
    let forecastHour: Int
  }

  static let supportedStepHours = 6

  static func supportedForecastHours(from requested: [Int]) -> [Int] {
    Array(Set(requested.filter { $0 >= 0 && $0 % supportedStepHours == 0 })).sorted()
  }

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
      let requested = Set(supportedForecastHours(from: forecastHours))
      selectedManifest.records = manifest.records.filter { requested.contains($0.forecastHour) }
    }
    return try? decodeSeries(selectedManifest)
  }

  static func fetchLatestAvailableSeries(
    forecastHours: [Int],
    progress: @Sendable (AIFSOpenDataProgress) async -> Void = { _ in }
  ) async throws -> RegionalWeatherSeries {
    let hours = supportedForecastHours(from: forecastHours)
    guard !hours.isEmpty else { throw AIFSError.empty }
    let candidates = recentRunCandidates()
    var lastError: Error?
    for (index, runDate) in candidates.enumerated() {
      try Task.checkCancellation()
      do {
        let manifest = try await fetchSeries(
          runDate: runDate,
          forecastHours: hours,
          attempt: index + 1,
          attemptCount: candidates.count,
          progress: progress
        )
        let totalBytes = manifest.records.reduce(0) { $0 + $1.byteCount }
        await progress(AIFSOpenDataProgress(
          completed: manifest.records.count,
          total: manifest.records.count,
          currentForecastHour: manifest.records.first?.forecastHour,
          downloadedBytes: totalBytes,
          runDate: manifest.runDate,
          attempt: index + 1,
          attemptCount: candidates.count,
          stage: .decoding,
          stageCompleted: 0,
          stageTotal: manifest.records.count
        ))
        let decoded = try await decodeSeries(manifest) {
          decodedCount, decodeTotal, forecastHour in
          await progress(AIFSOpenDataProgress(
            completed: manifest.records.count,
            total: manifest.records.count,
            currentForecastHour: forecastHour,
            downloadedBytes: totalBytes,
            runDate: manifest.runDate,
            attempt: index + 1,
            attemptCount: candidates.count,
            stage: .decoding,
            stageCompleted: decodedCount,
            stageTotal: decodeTotal
          ))
        }
        await progress(AIFSOpenDataProgress(
          completed: manifest.records.count,
          total: manifest.records.count,
          currentForecastHour: manifest.records.last?.forecastHour,
          downloadedBytes: totalBytes,
          runDate: manifest.runDate,
          attempt: index + 1,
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
    throw lastError ?? AIFSError.noAvailableRun
  }

  private static func fetchSeries(
    runDate: Date,
    forecastHours: [Int],
    attempt: Int,
    attemptCount: Int,
    progress: @Sendable (AIFSOpenDataProgress) async -> Void
  ) async throws -> AIFSManifest {
    var records: [AIFSFrameRecord] = []
    var downloadedBytes = 0
    for (index, hour) in forecastHours.enumerated() {
      try Task.checkCancellation()
      await progress(AIFSOpenDataProgress(
        completed: index,
        total: forecastHours.count,
        currentForecastHour: hour,
        downloadedBytes: downloadedBytes,
        runDate: runDate,
        attempt: attempt,
        attemptCount: attemptCount
      ))
      try Task.checkCancellation()
      let record = try await fetchFrame(AIFSRequest(runDate: runDate, forecastHour: hour))
      try Task.checkCancellation()
      records.append(record)
      downloadedBytes += record.byteCount
      await progress(AIFSOpenDataProgress(
        completed: index + 1,
        total: forecastHours.count,
        currentForecastHour: hour,
        downloadedBytes: downloadedBytes,
        runDate: runDate,
        attempt: attempt,
        attemptCount: attemptCount
      ))
      try Task.checkCancellation()
    }
    let manifest = AIFSManifest(runDate: runDate, fetchedAt: Date(), records: records)
    try saveManifest(manifest)
    return manifest
  }

  private static func fetchFrame(_ request: AIFSRequest) async throws -> AIFSFrameRecord {
    let fileURL = try cacheDirectory().appendingPathComponent(request.cacheName)
    if let size = fileSize(fileURL) {
      return AIFSFrameRecord(
        forecastHour: request.forecastHour,
        validTime: request.runDate.addingTimeInterval(Double(request.forecastHour) * 3_600),
        cloudFileURL: fileURL,
        byteCount: size
      )
    }
    guard let indexURL = request.indexURL, let gribURL = request.gribURL else {
      throw AIFSError.invalidURL
    }
    var indexRequest = URLRequest(url: indexURL)
    indexRequest.timeoutInterval = 25
    indexRequest.cachePolicy = .reloadIgnoringLocalCacheData
    try Task.checkCancellation()
    let (indexData, indexResponse) = try await WeatherDataTransport.data(for: indexRequest)
    try Task.checkCancellation()
    try validate(indexResponse, allowsPartial: false)
    let decoder = JSONDecoder()
    let records = indexData.split(separator: 0x0A).compactMap {
      try? decoder.decode(AIFSIndexRecord.self, from: Data($0))
    }
    guard let cloud = records.first(where: { $0.param == "tcc" }) else {
      throw AIFSError.missingTotalCloud
    }
    var rangeRequest = URLRequest(url: gribURL)
    rangeRequest.timeoutInterval = 35
    rangeRequest.cachePolicy = .reloadIgnoringLocalCacheData
    rangeRequest.setValue(
      "bytes=\(cloud.offset)-\(cloud.offset + cloud.length - 1)",
      forHTTPHeaderField: "Range"
    )
    try Task.checkCancellation()
    let (data, response) = try await WeatherDataTransport.data(for: rangeRequest)
    try Task.checkCancellation()
    try validate(response, allowsPartial: true)
    guard data.count == cloud.length, data.starts(with: [0x47, 0x52, 0x49, 0x42]) else {
      throw AIFSError.invalidRangePayload
    }
    try FileManager.default.createDirectory(at: try cacheDirectory(), withIntermediateDirectories: true)
    try data.write(to: fileURL, options: [.atomic])
    return AIFSFrameRecord(
      forecastHour: request.forecastHour,
      validTime: request.runDate.addingTimeInterval(Double(request.forecastHour) * 3_600),
      cloudFileURL: fileURL,
      byteCount: data.count
    )
  }

  private static func decodeSeries(
    _ manifest: AIFSManifest,
    progress: @Sendable (Int, Int, Int?) async -> Void
  ) async throws -> RegionalWeatherSeries {
    let records = manifest.records.sorted { $0.forecastHour < $1.forecastHour }
    guard !records.isEmpty else { throw AIFSError.empty }
    let workerCount: Int
    switch ProcessInfo.processInfo.thermalState {
    case .serious, .critical: workerCount = 1
    default: workerCount = min(2, records.count)
    }
    var frames: [RegionalWeatherFrame] = []
    frames.reserveCapacity(records.count)
    var completed = 0
    try await withThrowingTaskGroup(of: DecodedFrame.self) { group in
      var nextRecordIndex = 0
      for _ in 0..<workerCount {
        let record = records[nextRecordIndex]
        nextRecordIndex += 1
        group.addTask(priority: .userInitiated) {
          try Task.checkCancellation()
          return DecodedFrame(
            frame: try decodeFrame(record),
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
            return DecodedFrame(
              frame: try decodeFrame(record),
              forecastHour: record.forecastHour
            )
          }
        }
      }
    }
    frames.sort { $0.forecastHour < $1.forecastHour }
    return makeSeries(manifest, frames: frames)
  }

  private static func decodeSeries(_ manifest: AIFSManifest) throws -> RegionalWeatherSeries {
    let frames = try manifest.records.sorted { $0.forecastHour < $1.forecastHour }.map(decodeFrame)
    guard !frames.isEmpty else { throw AIFSError.empty }
    return makeSeries(manifest, frames: frames)
  }

  private static func makeSeries(
    _ manifest: AIFSManifest,
    frames: [RegionalWeatherFrame]
  ) -> RegionalWeatherSeries {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return RegionalWeatherSeries(
      model: .ecmwfAIFS,
      sourceText: "ECMWF AIFS Single v2 0.25° AI予報 · 全雲量",
      runDate: manifest.runDate,
      cycleHourUTC: calendar.component(.hour, from: manifest.runDate),
      fetchedAt: manifest.fetchedAt,
      frames: frames,
      totalByteCount: manifest.records.reduce(0) { $0 + $1.byteCount },
      byteCountByForecastHour: Dictionary(uniqueKeysWithValues: manifest.records.map {
        ($0.forecastHour, $0.byteCount)
      })
    )
  }

  private static func decodeFrame(_ record: AIFSFrameRecord) throws -> RegionalWeatherFrame {
    let data = try Data(contentsOf: record.cloudFileURL, options: .mappedIfSafe)
    guard let message = try GRIB2Message.messages(in: data).first else { throw AIFSError.invalidGrid }
    let values = try message.decodeValues(from: data)
    let grid = message.grid
    guard values.count == grid.ni * grid.nj else { throw AIFSError.invalidGrid }
    let rows = (0..<grid.nj)
      .filter { (0...55).contains(grid.latitude(forRow: $0)) }
      .sorted { grid.latitude(forRow: $0) > grid.latitude(forRow: $1) }
    let columns = (0..<grid.ni)
      .filter { (100...170).contains(grid.longitude(forColumn: $0)) }
      .sorted { grid.longitude(forColumn: $0) < grid.longitude(forColumn: $1) }
    guard rows.count == 221, columns.count == 281 else { throw AIFSError.invalidGrid }
    var cloud: [Float] = []
    cloud.reserveCapacity(rows.count * columns.count)
    for row in rows {
      for column in columns {
        let raw = values[row * grid.ni + column]
        cloud.append(Float(min(max(raw > 1.5 ? raw / 100 : raw, 0), 1)))
      }
    }
    return RegionalWeatherFrame(
      forecastHour: record.forecastHour,
      validTime: record.validTime,
      width: columns.count,
      height: rows.count,
      latitudeFirst: 55,
      longitudeFirst: 100,
      latitudeLast: 0,
      longitudeLast: 170,
      latitudeIncrement: 0.25,
      longitudeIncrement: 0.25,
      cloudLayerMode: .totalOnly,
      totalCloud: cloud,
      lowCloud: [],
      middleCloud: [],
      highCloud: [],
      precipitationMMH: [Float](repeating: 0, count: cloud.count),
      verticalCloudFields: nil
    )
  }

  private static func recentRunCandidates(now: Date = Date()) -> [Date] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let adjusted = calendar.date(byAdding: .hour, value: -7, to: now) ?? now
    let cycle = calendar.component(.hour, from: adjusted) / 6 * 6
    guard let base = calendar.date(bySettingHour: cycle, minute: 0, second: 0, of: adjusted) else { return [] }
    return stride(from: 0, through: 30, by: 6).compactMap {
      calendar.date(byAdding: .hour, value: -$0, to: base)
    }
  }

  private static func validate(_ response: URLResponse, allowsPartial: Bool) throws {
    guard let http = response as? HTTPURLResponse else { return }
    let valid = allowsPartial ? http.statusCode == 206 : (200...299).contains(http.statusCode)
    guard valid else { throw AIFSError.badStatus(http.statusCode) }
  }

  private static func fileSize(_ url: URL) -> Int? {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
          let size = attributes[.size] as? NSNumber,
          size.intValue > 16 else { return nil }
    return size.intValue
  }

  private static func cacheDirectory() throws -> URL {
    try FileManager.default
      .url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("ExtremeWeatherAIFSOpenData", isDirectory: true)
  }

  private static func manifestURL() throws -> URL {
    try cacheDirectory().appendingPathComponent("aifs_cloud_manifest_v1.json")
  }

  private static func saveManifest(_ manifest: AIFSManifest) throws {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(manifest).write(to: try manifestURL(), options: [.atomic])
  }

  private static func cachedManifest() -> AIFSManifest? {
    guard let data = try? Data(contentsOf: try manifestURL()) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard var manifest = try? decoder.decode(AIFSManifest.self, from: data),
          let directory = try? cacheDirectory() else { return nil }
    manifest.records = manifest.records.map { record in
      var copy = record
      copy.cloudFileURL = directory.appendingPathComponent(record.cloudFileURL.lastPathComponent)
      return copy
    }
    guard manifest.records.allSatisfy({ FileManager.default.fileExists(atPath: $0.cloudFileURL.path) }) else {
      return nil
    }
    return manifest
  }
}

private enum AIFSError: LocalizedError {
  case invalidURL
  case badStatus(Int)
  case missingTotalCloud
  case invalidRangePayload
  case invalidGrid
  case empty
  case noAvailableRun

  var errorDescription: String? {
    switch self {
    case .invalidURL: "AIFS Open DataのURLを作成できませんでした。"
    case .badStatus(let status): "AIFS Open Dataの取得に失敗しました。HTTP \(status)"
    case .missingTotalCloud: "AIFS Open Dataに全雲量がありません。"
    case .invalidRangePayload: "AIFS Open DataのRange応答が不正です。"
    case .invalidGrid: "AIFS Open Dataの格子を読み取れませんでした。"
    case .empty: "AIFSの予報時刻が空です。"
    case .noAvailableRun: "利用可能なAIFS実行を見つけられませんでした。"
    }
  }
}
