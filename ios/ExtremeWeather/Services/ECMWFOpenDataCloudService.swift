import Foundation

struct ECMWFOpenDataProgress: Equatable, Sendable {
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

private struct ECMWFOpenDataIndexRecord: Decodable, Sendable {
  var param: String
  var levelType: String?
  var level: String?
  var offset: Int
  var length: Int

  private enum CodingKeys: String, CodingKey {
    case param
    case levelType = "levtype"
    case level = "levelist"
    case offset = "_offset"
    case length = "_length"
  }
}

private struct ECMWFOpenDataFrameRecord: Codable, Equatable, Sendable {
  var forecastHour: Int
  var validTime: Date
  var totalCloudFileURL: URL
  var precipitationRateFileURL: URL
  var pressureLevelFileURL: URL?
  var totalCloudByteCount: Int
  var precipitationRateByteCount: Int
  var pressureLevelByteCount: Int?
}

private struct ECMWFOpenDataManifest: Codable, Equatable, Sendable {
  var runDate: Date
  var fetchedAt: Date
  var records: [ECMWFOpenDataFrameRecord]
}

private struct ECMWFOpenDataRequest: Hashable, Sendable {
  var runDate: Date
  var forecastHour: Int

  var indexURL: URL? { URL(string: baseURLString + ".index") }
  var gribURL: URL? { URL(string: baseURLString + ".grib2") }

  var cachePrefix: String {
    "ecmwf_\(dateString)_\(cycleString)_f\(String(format: "%03d", forecastHour))"
  }

  private var baseURLString: String {
    let stamp = "\(dateString)\(cycleString)0000"
    return "https://data.ecmwf.int/forecasts/\(dateString)/\(cycleString)z/ifs/0p25/oper/\(stamp)-\(forecastHour)h-oper-fc"
  }

  private var dateString: String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd"
    return formatter.string(from: runDate)
  }

  private var cycleString: String {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return String(format: "%02d", calendar.component(.hour, from: runDate))
  }
}

enum ECMWFOpenDataCloudStore {
  static let shortForecastHours = [0, 3, 6, 9, 12, 18, 24]

  static func cachedSummary() -> RegionalWeatherCacheSummary? {
    guard let manifest = cachedManifest() else { return nil }
    return RegionalWeatherCacheSummary(
      forecastHours: Set(manifest.records.map(\.forecastHour)),
      totalByteCount: manifest.records.reduce(0) {
        $0 + $1.totalCloudByteCount + $1.precipitationRateByteCount + ($1.pressureLevelByteCount ?? 0)
      }
    )
  }

  static func cachedSeries(forecastHours: [Int]? = nil) -> RegionalWeatherSeries? {
    guard let manifest = cachedManifest() else { return nil }
    var selectedManifest = manifest
    if let forecastHours {
      let requested = Set(forecastHours)
      selectedManifest.records = manifest.records.filter { requested.contains($0.forecastHour) }
    }
    return try? ECMWFOpenDataCloudDecoder().decodeSeries(from: selectedManifest)
  }

  static func fetchLatestAvailableSeries(
    forecastHours: [Int] = shortForecastHours,
    progress: @Sendable (ECMWFOpenDataProgress) async -> Void = { _ in }
  ) async throws -> RegionalWeatherSeries {
    var lastError: Error?
    let candidates = recentRunCandidates(maxForecastHour: forecastHours.max() ?? 24)
    for (attemptIndex, runDate) in candidates.enumerated() {
      try Task.checkCancellation()
      do {
        let manifest = try await fetchSeries(
          runDate: runDate,
          forecastHours: forecastHours.sorted(),
          attempt: attemptIndex + 1,
          attemptCount: candidates.count,
          progress: progress
        )
        let totalBytes = manifest.records.reduce(0) {
          $0 + $1.totalCloudByteCount
            + $1.precipitationRateByteCount
            + ($1.pressureLevelByteCount ?? 0)
        }
        await progress(ECMWFOpenDataProgress(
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
        let decoder = ECMWFOpenDataCloudDecoder()
        let decoded = try await decoder.decodeSeries(from: manifest) {
          decodedCount, decodeTotal, forecastHour in
          await progress(ECMWFOpenDataProgress(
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
        await progress(ECMWFOpenDataProgress(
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
    throw lastError ?? ECMWFOpenDataError.noAvailableRun
  }

  private static func fetchSeries(
    runDate: Date,
    forecastHours: [Int],
    attempt: Int,
    attemptCount: Int,
    progress: @Sendable (ECMWFOpenDataProgress) async -> Void
  ) async throws -> ECMWFOpenDataManifest {
    var records: [ECMWFOpenDataFrameRecord] = []
    var downloadedBytes = 0

    for (index, forecastHour) in forecastHours.enumerated() {
      try Task.checkCancellation()
      await progress(ECMWFOpenDataProgress(
        completed: index,
        total: forecastHours.count,
        currentForecastHour: forecastHour,
        downloadedBytes: downloadedBytes,
        runDate: runDate,
        attempt: attempt,
        attemptCount: attemptCount
      ))
      try Task.checkCancellation()
      let record = try await fetchFrame(
        request: ECMWFOpenDataRequest(runDate: runDate, forecastHour: forecastHour)
      )
      try Task.checkCancellation()
      records.append(record)
      downloadedBytes += record.totalCloudByteCount
        + record.precipitationRateByteCount
        + (record.pressureLevelByteCount ?? 0)
      await progress(ECMWFOpenDataProgress(
        completed: index + 1,
        total: forecastHours.count,
        currentForecastHour: forecastHour,
        downloadedBytes: downloadedBytes,
        runDate: runDate,
        attempt: attempt,
        attemptCount: attemptCount
      ))
      try Task.checkCancellation()
    }

    let manifest = ECMWFOpenDataManifest(runDate: runDate, fetchedAt: Date(), records: records)
    try saveManifest(manifest)
    let activeFiles = Set(records.flatMap { record in
      [record.totalCloudFileURL, record.precipitationRateFileURL]
        + (record.pressureLevelFileURL.map { [$0] } ?? [])
    })
    pruneObsoleteCache(keeping: activeFiles)
    return manifest
  }

  private static func fetchFrame(request: ECMWFOpenDataRequest) async throws -> ECMWFOpenDataFrameRecord {
    let totalCloudURL = try cacheDirectory().appendingPathComponent("\(request.cachePrefix)_tcc.grib2")
    let precipitationRateURL = try cacheDirectory().appendingPathComponent("\(request.cachePrefix)_tprate.grib2")
    let pressureLevelURL = try cacheDirectory().appendingPathComponent("\(request.cachePrefix)_pl_rh_wind_temp_v2.grib2")
    if let totalSize = fileSize(totalCloudURL),
       let precipitationSize = fileSize(precipitationRateURL),
       let pressureLevelSize = fileSize(pressureLevelURL) {
      return frameRecord(
        request: request,
        totalCloudURL: totalCloudURL,
        precipitationRateURL: precipitationRateURL,
        pressureLevelURL: pressureLevelURL,
        totalCloudSize: totalSize,
        precipitationRateSize: precipitationSize,
        pressureLevelSize: pressureLevelSize
      )
    }

    guard let indexURL = request.indexURL,
          let gribURL = request.gribURL else {
      throw ECMWFOpenDataError.invalidURL
    }
    var indexRequest = URLRequest(url: indexURL)
    indexRequest.timeoutInterval = 25
    indexRequest.cachePolicy = .reloadIgnoringLocalCacheData
    try Task.checkCancellation()
    let (indexData, indexResponse) = try await WeatherDataTransport.data(for: indexRequest)
    try Task.checkCancellation()
    try validate(response: indexResponse, allowsPartialContent: false)
    let indexRecords = try decodeIndex(indexData)
    guard let totalCloudRange = indexRecords.first(where: { $0.param == "tcc" }),
          let precipitationRateRange = indexRecords.first(where: { $0.param == "tprate" }) else {
      throw ECMWFOpenDataError.missingFields
    }
    let pressureLevels = Set(["700", "500", "300"])
    let pressureParameters = Set(["r", "u", "v", "t"])
    let pressureLevelRanges = indexRecords.filter {
      $0.levelType == "pl"
        && pressureLevels.contains($0.level ?? "")
        && pressureParameters.contains($0.param)
    }
    guard pressureLevelRanges.count == pressureLevels.count * pressureParameters.count else {
      throw ECMWFOpenDataError.missingPressureLevelFields
    }

    async let totalCloudData = cachedOrFetchedData(
      at: totalCloudURL,
      record: totalCloudRange,
      sourceURL: gribURL
    )
    async let precipitationRateData = cachedOrFetchedData(
      at: precipitationRateURL,
      record: precipitationRateRange,
      sourceURL: gribURL
    )
    async let pressureData = cachedOrFetchedRanges(
      at: pressureLevelURL,
      records: pressureLevelRanges,
      sourceURL: gribURL
    )
    let (cloudData, rainData, verticalData) = try await (
      totalCloudData,
      precipitationRateData,
      pressureData
    )
    try FileManager.default.createDirectory(at: try cacheDirectory(), withIntermediateDirectories: true)
    try cloudData.write(to: totalCloudURL, options: [.atomic])
    try rainData.write(to: precipitationRateURL, options: [.atomic])
    try verticalData.write(to: pressureLevelURL, options: [.atomic])
    return frameRecord(
      request: request,
      totalCloudURL: totalCloudURL,
      precipitationRateURL: precipitationRateURL,
      pressureLevelURL: pressureLevelURL,
      totalCloudSize: cloudData.count,
      precipitationRateSize: rainData.count,
      pressureLevelSize: verticalData.count
    )
  }

  private static func cachedOrFetchedData(
    at cacheURL: URL,
    record: ECMWFOpenDataIndexRecord,
    sourceURL: URL
  ) async throws -> Data {
    if fileSize(cacheURL) != nil {
      return try Data(contentsOf: cacheURL)
    }
    return try await fetchRange(record, from: sourceURL)
  }

  private static func cachedOrFetchedRanges(
    at cacheURL: URL,
    records: [ECMWFOpenDataIndexRecord],
    sourceURL: URL
  ) async throws -> Data {
    if fileSize(cacheURL) != nil {
      return try Data(contentsOf: cacheURL)
    }
    return try await withThrowingTaskGroup(of: (Int, Data).self) { group in
      for (index, record) in records.enumerated() {
        group.addTask {
          try Task.checkCancellation()
          return (index, try await fetchRange(record, from: sourceURL))
        }
      }
      var chunks = [Data?](repeating: nil, count: records.count)
      for try await (index, data) in group {
        try Task.checkCancellation()
        chunks[index] = data
      }
      var combined = Data()
      combined.reserveCapacity(chunks.compactMap { $0?.count }.reduce(0, +))
      for chunk in chunks {
        guard let chunk else { throw ECMWFOpenDataError.invalidRangePayload }
        combined.append(chunk)
      }
      return combined
    }
  }

  private static func fetchRange(_ record: ECMWFOpenDataIndexRecord, from url: URL) async throws -> Data {
    guard record.offset >= 0, record.length > 0 else {
      throw ECMWFOpenDataError.invalidIndex
    }
    var request = URLRequest(url: url)
    request.timeoutInterval = 35
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue(
      "bytes=\(record.offset)-\(record.offset + record.length - 1)",
      forHTTPHeaderField: "Range"
    )
    try Task.checkCancellation()
    let (data, response) = try await WeatherDataTransport.data(for: request)
    try Task.checkCancellation()
    try validate(response: response, allowsPartialContent: true)
    guard data.count == record.length,
          data.starts(with: [0x47, 0x52, 0x49, 0x42]) else {
      throw ECMWFOpenDataError.invalidRangePayload
    }
    return data
  }

  private static func validate(response: URLResponse, allowsPartialContent: Bool) throws {
    guard let response = response as? HTTPURLResponse else { return }
    let validStatuses = allowsPartialContent ? [206] : Array(200...299)
    guard validStatuses.contains(response.statusCode) else {
      throw ECMWFOpenDataError.badStatus(response.statusCode)
    }
  }

  private static func decodeIndex(_ data: Data) throws -> [ECMWFOpenDataIndexRecord] {
    let decoder = JSONDecoder()
    let records = data.split(separator: 0x0A).compactMap { line in
      try? decoder.decode(ECMWFOpenDataIndexRecord.self, from: Data(line))
    }
    guard !records.isEmpty else { throw ECMWFOpenDataError.invalidIndex }
    return records
  }

  private static func frameRecord(
    request: ECMWFOpenDataRequest,
    totalCloudURL: URL,
    precipitationRateURL: URL,
    pressureLevelURL: URL,
    totalCloudSize: Int,
    precipitationRateSize: Int,
    pressureLevelSize: Int
  ) -> ECMWFOpenDataFrameRecord {
    ECMWFOpenDataFrameRecord(
      forecastHour: request.forecastHour,
      validTime: request.runDate.addingTimeInterval(Double(request.forecastHour) * 3_600),
      totalCloudFileURL: totalCloudURL,
      precipitationRateFileURL: precipitationRateURL,
      pressureLevelFileURL: pressureLevelURL,
      totalCloudByteCount: totalCloudSize,
      precipitationRateByteCount: precipitationRateSize,
      pressureLevelByteCount: pressureLevelSize
    )
  }

  private static func recentRunCandidates(
    now: Date = Date(),
    maxForecastHour: Int
  ) -> [Date] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    let availabilityAdjusted = calendar.date(byAdding: .hour, value: -7, to: now) ?? now
    let hour = calendar.component(.hour, from: availabilityAdjusted)
    let requiresExtendedRun = maxForecastHour > 144
    let cycleHour = requiresExtendedRun ? (hour >= 12 ? 12 : 0) : hour / 6 * 6
    guard let base = calendar.date(
      bySettingHour: cycleHour,
      minute: 0,
      second: 0,
      of: availabilityAdjusted
    ) else {
      return []
    }
    let candidateStep = requiresExtendedRun ? 12 : 6
    let candidateWindow = requiresExtendedRun ? 36 : 24
    return stride(from: 0, through: candidateWindow, by: candidateStep).compactMap {
      calendar.date(byAdding: .hour, value: -$0, to: base)
    }
  }

  private static func fileSize(_ url: URL) -> Int? {
    guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
          let size = attributes[.size] as? NSNumber,
          size.intValue > 16 else {
      return nil
    }
    return size.intValue
  }

  private static func cacheDirectory() throws -> URL {
    try FileManager.default
      .url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
      .appendingPathComponent("ExtremeWeatherECMWFOpenData", isDirectory: true)
  }

  private static func manifestURL() throws -> URL {
    try cacheDirectory().appendingPathComponent("ecmwf_cloud_manifest_vertical_temperature_v2.json")
  }

  private static func saveManifest(_ manifest: ECMWFOpenDataManifest) throws {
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

  private static func cachedManifest() -> ECMWFOpenDataManifest? {
    guard let data = try? Data(contentsOf: try manifestURL()) else { return nil }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard var manifest = try? decoder.decode(ECMWFOpenDataManifest.self, from: data),
          let directory = try? cacheDirectory() else {
      return nil
    }
    manifest.records = manifest.records.map { record in
      var relocated = record
      relocated.totalCloudFileURL = directory.appendingPathComponent(
        record.totalCloudFileURL.lastPathComponent
      )
      relocated.precipitationRateFileURL = directory.appendingPathComponent(
        record.precipitationRateFileURL.lastPathComponent
      )
      relocated.pressureLevelFileURL = record.pressureLevelFileURL.map {
        directory.appendingPathComponent($0.lastPathComponent)
      }
      return relocated
    }
    guard manifest.records.allSatisfy({
            FileManager.default.fileExists(atPath: $0.totalCloudFileURL.path)
              && FileManager.default.fileExists(atPath: $0.precipitationRateFileURL.path)
              && $0.pressureLevelFileURL.map {
                FileManager.default.fileExists(atPath: $0.path)
              } == true
          }) else { return nil }
    return manifest
  }
}

private struct DecodedECMWFFrame: @unchecked Sendable {
  let frame: RegionalWeatherFrame
  let forecastHour: Int
}

private struct ECMWFOpenDataCloudDecoder {
  func decodeSeries(
    from manifest: ECMWFOpenDataManifest,
    progress: @Sendable (Int, Int, Int?) async -> Void
  ) async throws -> RegionalWeatherSeries {
    let records = manifest.records.sorted { $0.forecastHour < $1.forecastHour }
    guard !records.isEmpty else { throw ECMWFOpenDataError.empty }
    let workerCount: Int
    switch ProcessInfo.processInfo.thermalState {
    case .serious, .critical: workerCount = 1
    default: workerCount = min(2, records.count)
    }
    var frames: [RegionalWeatherFrame] = []
    frames.reserveCapacity(records.count)
    var completed = 0
    try await withThrowingTaskGroup(of: DecodedECMWFFrame.self) { group in
      var nextRecordIndex = 0
      for _ in 0..<workerCount {
        let record = records[nextRecordIndex]
        nextRecordIndex += 1
        group.addTask(priority: .userInitiated) {
          try Task.checkCancellation()
          return DecodedECMWFFrame(
            frame: try ECMWFOpenDataCloudDecoder().decodeFrame(record),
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
            return DecodedECMWFFrame(
              frame: try ECMWFOpenDataCloudDecoder().decodeFrame(record),
              forecastHour: record.forecastHour
            )
          }
        }
      }
    }
    frames.sort { $0.forecastHour < $1.forecastHour }
    return makeSeries(from: manifest, frames: frames)
  }

  func decodeSeries(from manifest: ECMWFOpenDataManifest) throws -> RegionalWeatherSeries {
    let frames = try manifest.records.sorted { $0.forecastHour < $1.forecastHour }.map(decodeFrame)
    guard !frames.isEmpty else { throw ECMWFOpenDataError.empty }
    return makeSeries(from: manifest, frames: frames)
  }

  private func makeSeries(
    from manifest: ECMWFOpenDataManifest,
    frames: [RegionalWeatherFrame]
  ) -> RegionalWeatherSeries {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return RegionalWeatherSeries(
      model: .ecmwfIFS,
      sourceText: "ECMWF IFS 0.25° Open Data · 全雲量 + 気圧面湿度・風",
      runDate: manifest.runDate,
      cycleHourUTC: calendar.component(.hour, from: manifest.runDate),
      fetchedAt: manifest.fetchedAt,
      frames: frames,
      totalByteCount: manifest.records.reduce(0) {
        $0 + $1.totalCloudByteCount
          + $1.precipitationRateByteCount
          + ($1.pressureLevelByteCount ?? 0)
      },
      byteCountByForecastHour: Dictionary(
        uniqueKeysWithValues: manifest.records.map {
          (
            $0.forecastHour,
            $0.totalCloudByteCount
              + $0.precipitationRateByteCount
              + ($0.pressureLevelByteCount ?? 0)
          )
        }
      )
    )
  }

  private func decodeFrame(_ record: ECMWFOpenDataFrameRecord) throws -> RegionalWeatherFrame {
    let cloudData = try Data(contentsOf: record.totalCloudFileURL, options: .mappedIfSafe)
    let rainData = try Data(contentsOf: record.precipitationRateFileURL, options: .mappedIfSafe)
    let pressureData = try record.pressureLevelFileURL.map {
      try Data(contentsOf: $0, options: .mappedIfSafe)
    }
    guard let cloudMessage = try GRIB2Message.messages(in: cloudData).first,
          let rainMessage = try GRIB2Message.messages(in: rainData).first,
          cloudMessage.grid == rainMessage.grid else {
      throw ECMWFOpenDataError.incompatibleGrid
    }
    let cloudValues = try cloudMessage.decodeValues(from: cloudData)
    let precipitationRate = try rainMessage.decodeValues(from: rainData)
    let grid = cloudMessage.grid
    guard cloudValues.count == grid.ni * grid.nj,
          precipitationRate.count == cloudValues.count else {
      throw ECMWFOpenDataError.incompatibleGrid
    }

    let rows = (0..<grid.nj)
      .filter { (0...55).contains(grid.latitude(forRow: $0)) }
      .sorted { grid.latitude(forRow: $0) > grid.latitude(forRow: $1) }
    let columns = (0..<grid.ni)
      .filter { (100...170).contains(grid.longitude(forColumn: $0)) }
      .sorted { grid.longitude(forColumn: $0) < grid.longitude(forColumn: $1) }
    guard rows.count == 221, columns.count == 281 else {
      throw ECMWFOpenDataError.incompatibleGrid
    }

    var totalCloud: [Float] = []
    var precipitationMMH: [Float] = []
    totalCloud.reserveCapacity(rows.count * columns.count)
    precipitationMMH.reserveCapacity(rows.count * columns.count)
    for row in rows {
      for column in columns {
        let sourceIndex = row * grid.ni + column
        let cloud = cloudValues[sourceIndex]
        totalCloud.append(Float(min(max(cloud > 1.5 ? cloud / 100 : cloud, 0), 1)))
        precipitationMMH.append(Float(max(0, precipitationRate[sourceIndex] * 3_600)))
      }
    }
    let verticalCloudFields = try pressureData.flatMap {
      try decodeVerticalCloudFields(
        data: $0,
        grid: grid,
        rows: rows,
        columns: columns
      )
    }
    let synopticFields = verticalCloudFields.map {
      RegionalSynopticFields(
        meanSeaLevelPressureHPa: nil,
        geopotentialHeight500M: nil,
        temperature850K: nil,
        relativeHumidity700: $0.relativeHumidity700,
        uWind300: $0.uWind300,
        vWind300: $0.vWind300,
        verticalVelocity500: $0.verticalVelocity500
      )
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
      totalCloud: totalCloud,
      lowCloud: [],
      middleCloud: [],
      highCloud: [],
      precipitationMMH: precipitationMMH,
      verticalCloudFields: verticalCloudFields,
      synopticFields: synopticFields
    )
  }

  private func decodeVerticalCloudFields(
    data: Data,
    grid: GRIB2Grid,
    rows: [Int],
    columns: [Int]
  ) throws -> RegionalVerticalCloudFields? {
    let messages = try GRIB2Message.messages(in: data)
    let outputCount = rows.count * columns.count

    func croppedValues(category: Int, number: Int, pressureHPa: Int) throws -> [Float]? {
      guard let message = messages.first(where: {
        $0.parameterCategory == category
          && $0.parameterNumber == number
          && $0.firstSurfaceType == 100
          && $0.firstSurfaceValue == pressureHPa * 100
          && $0.grid == grid
      }) else {
        return nil
      }
      let values = try message.decodeValues(from: data)
      guard values.count == grid.ni * grid.nj else { return nil }
      var cropped: [Float] = []
      cropped.reserveCapacity(outputCount)
      for row in rows {
        for column in columns {
          cropped.append(Float(values[row * grid.ni + column]))
        }
      }
      return cropped
    }

    guard let humidity700Raw = try croppedValues(category: 1, number: 1, pressureHPa: 700),
          let humidity500Raw = try croppedValues(category: 1, number: 1, pressureHPa: 500),
          let humidity300Raw = try croppedValues(category: 1, number: 1, pressureHPa: 300),
          let uWind700 = try croppedValues(category: 2, number: 2, pressureHPa: 700),
          let uWind500 = try croppedValues(category: 2, number: 2, pressureHPa: 500),
          let uWind300 = try croppedValues(category: 2, number: 2, pressureHPa: 300),
          let vWind700 = try croppedValues(category: 2, number: 3, pressureHPa: 700),
          let vWind500 = try croppedValues(category: 2, number: 3, pressureHPa: 500),
          let vWind300 = try croppedValues(category: 2, number: 3, pressureHPa: 300),
          let temperature700 = try croppedValues(category: 0, number: 0, pressureHPa: 700),
          let temperature500 = try croppedValues(category: 0, number: 0, pressureHPa: 500),
          let temperature300 = try croppedValues(category: 0, number: 0, pressureHPa: 300) else {
      return nil
    }

    func normalizedHumidity(_ values: [Float]) -> [Float] {
      values.map { min(max($0 / 100, 0), 1) }
    }
    func cloudSupport(_ values: [Float], lower: Float, upper: Float) -> [Float] {
      normalizedHumidity(values).map { value in
        let amount = min(max((value - lower) / max(upper - lower, 0.001), 0), 1)
        return amount * amount * (3 - 2 * amount)
      }
    }
    return RegionalVerticalCloudFields(
      // ECMWF Open Data does not expose pressure-level cloud cover in this
      // subset. Derive a conservative support mask from RH; unlike GFS this is
      // only used to limit vertical shaping, never to create cloud by itself.
      cloudCover700: cloudSupport(humidity700Raw, lower: 0.72, upper: 0.96),
      cloudCover500: cloudSupport(humidity500Raw, lower: 0.70, upper: 0.95),
      cloudCover300: cloudSupport(humidity300Raw, lower: 0.68, upper: 0.94),
      relativeHumidity700: normalizedHumidity(humidity700Raw),
      relativeHumidity500: normalizedHumidity(humidity500Raw),
      relativeHumidity300: normalizedHumidity(humidity300Raw),
      verticalVelocity700: [Float](repeating: 0, count: outputCount),
      verticalVelocity500: [Float](repeating: 0, count: outputCount),
      verticalVelocity300: [Float](repeating: 0, count: outputCount),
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
}

private enum ECMWFOpenDataError: LocalizedError {
  case invalidURL
  case badStatus(Int)
  case invalidIndex
  case missingFields
  case missingPressureLevelFields
  case invalidRangePayload
  case incompatibleGrid
  case empty
  case noAvailableRun

  var errorDescription: String? {
    switch self {
    case .invalidURL: "ECMWF Open DataのURLを作成できませんでした。"
    case .badStatus(let status): "ECMWF Open Dataの取得に失敗しました。HTTP \(status)"
    case .invalidIndex: "ECMWF Open Dataの索引を読み取れませんでした。"
    case .missingFields: "ECMWF Open Dataに全雲量または降水率がありません。"
    case .missingPressureLevelFields: "ECMWF Open Dataに700/500/300 hPaの湿度・風がありません。"
    case .invalidRangePayload: "ECMWF Open DataのRange応答が不正です。"
    case .incompatibleGrid: "ECMWF Open Dataの格子が一致しません。"
    case .empty: "ECMWF Open Dataの予報時刻が空です。"
    case .noAvailableRun: "利用可能なECMWF IFS実行を見つけられませんでした。"
    }
  }
}
