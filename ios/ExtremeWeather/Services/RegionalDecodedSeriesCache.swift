import Foundation

/// GRIB の解析結果を、そのまま再利用できる Float 配列として保存するキャッシュ。
///
/// 元の GRIB は通信キャッシュとして残し、このキャッシュは表示開始を速くするためだけに使う。
/// 1 フレームずつ別ファイルにすることで、14 日分を一度に Data へ複製しない。
enum RegionalDecodedSeriesCache {
  private static let formatVersion = 2
  private static let magic = Data("R3DFRM02".utf8)
  private static let lock = NSLock()

  private struct ByteCountEntry: Codable {
    var forecastHour: Int
    var byteCount: Int
  }

  private struct SeriesMetadata: Codable {
    var version: Int
    var model: RegionalForecastModel
    var sourceText: String
    var runDate: Date
    var cycleHourUTC: Int
    var fetchedAt: Date
    var forecastHours: [Int]
    var byteCounts: [ByteCountEntry]
  }

  private struct FrameHeader: Codable {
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
  }

  static func load(
    model: RegionalForecastModel,
    forecastHours: [Int]
  ) -> RegionalWeatherSeries? {
    guard model != .offline, !forecastHours.isEmpty else { return nil }
    lock.lock()
    defer { lock.unlock() }

    do {
      let modelDirectory = try modelDirectory(for: model, creates: false)
      let pointerData = try Data(contentsOf: modelDirectory.appendingPathComponent("latest.txt"))
      guard let runName = String(data: pointerData, encoding: .utf8)?
        .trimmingCharacters(in: .whitespacesAndNewlines),
        !runName.isEmpty else {
        return nil
      }
      let runDirectory = modelDirectory.appendingPathComponent(runName, isDirectory: true)
      let metadataData = try Data(contentsOf: runDirectory.appendingPathComponent("metadata.plist"))
      let metadata = try PropertyListDecoder().decode(SeriesMetadata.self, from: metadataData)
      guard metadata.version == formatVersion, metadata.model == model else { return nil }

      let requested = Array(Set(forecastHours)).sorted()
      guard Set(requested).isSubset(of: Set(metadata.forecastHours)) else { return nil }
      let frames = try requested.map { forecastHour in
        try decodeFrame(from: frameURL(in: runDirectory, forecastHour: forecastHour))
      }
      let availableByteCounts = Dictionary(
        uniqueKeysWithValues: metadata.byteCounts.map { ($0.forecastHour, $0.byteCount) }
      )
      let selectedByteCounts = availableByteCounts.filter { requested.contains($0.key) }
      return RegionalWeatherSeries(
        model: metadata.model,
        sourceText: metadata.sourceText,
        runDate: metadata.runDate,
        cycleHourUTC: metadata.cycleHourUTC,
        fetchedAt: metadata.fetchedAt,
        frames: frames,
        totalByteCount: selectedByteCounts.values.reduce(0, +),
        byteCountByForecastHour: selectedByteCounts
      )
    } catch {
      return nil
    }
  }

  static func store(_ series: RegionalWeatherSeries) {
    guard series.model != .offline, !series.frames.isEmpty else { return }
    lock.lock()
    defer { lock.unlock() }

    do {
      let modelDirectory = try modelDirectory(for: series.model, creates: true)
      let runName = runIdentifier(for: series)
      let runDirectory = modelDirectory.appendingPathComponent(runName, isDirectory: true)
      try FileManager.default.createDirectory(
        at: runDirectory,
        withIntermediateDirectories: true
      )

      for frame in series.frames {
        let data = try encode(frame: frame)
        try data.write(
          to: frameURL(in: runDirectory, forecastHour: frame.forecastHour),
          options: [.atomic]
        )
      }

      let existing = loadMetadataIfPresent(in: runDirectory)
      let combinedHours = Set(existing?.forecastHours ?? []).union(series.frames.map(\.forecastHour))
      var byteCounts = Dictionary(
        uniqueKeysWithValues: (existing?.byteCounts ?? []).map { ($0.forecastHour, $0.byteCount) }
      )
      for (hour, count) in series.byteCountByForecastHour {
        byteCounts[hour] = count
      }
      let metadata = SeriesMetadata(
        version: formatVersion,
        model: series.model,
        sourceText: series.sourceText,
        runDate: series.runDate,
        cycleHourUTC: series.cycleHourUTC,
        fetchedAt: max(existing?.fetchedAt ?? .distantPast, series.fetchedAt),
        forecastHours: combinedHours.sorted(),
        byteCounts: byteCounts
          .map { ByteCountEntry(forecastHour: $0.key, byteCount: $0.value) }
          .sorted { $0.forecastHour < $1.forecastHour }
      )
      let encoder = PropertyListEncoder()
      encoder.outputFormat = .binary
      try encoder.encode(metadata).write(
        to: runDirectory.appendingPathComponent("metadata.plist"),
        options: [.atomic]
      )
      let latestPointer = modelDirectory.appendingPathComponent("latest.txt")
      if shouldPromoteToLatest(series: series, pointerURL: latestPointer, modelDirectory: modelDirectory) {
        try Data(runName.utf8).write(to: latestPointer, options: [.atomic])
      }
      pruneOldRuns(in: modelDirectory, keeping: runName)
    } catch {
      // 表示用の補助キャッシュなので、保存失敗は元 GRIB の利用を妨げない。
    }
  }

  private static func encode(frame: RegionalWeatherFrame) throws -> Data {
    let header = FrameHeader(
      forecastHour: frame.forecastHour,
      validTime: frame.validTime,
      width: frame.width,
      height: frame.height,
      latitudeFirst: frame.latitudeFirst,
      longitudeFirst: frame.longitudeFirst,
      latitudeLast: frame.latitudeLast,
      longitudeLast: frame.longitudeLast,
      latitudeIncrement: frame.latitudeIncrement,
      longitudeIncrement: frame.longitudeIncrement,
      cloudLayerMode: frame.cloudLayerMode
    )
    let headerData = try JSONEncoder().encode(header)
    var result = Data()
    result.reserveCapacity(
      magic.count + 8 + headerData.count + frame.totalCloud.count * MemoryLayout<Float>.size * 8
    )
    result.append(magic)
    result.appendUInt64(UInt64(headerData.count))
    result.append(headerData)
    result.appendFloatArray(frame.totalCloud)
    result.appendFloatArray(frame.lowCloud)
    result.appendFloatArray(frame.middleCloud)
    result.appendFloatArray(frame.highCloud)
    result.appendFloatArray(frame.precipitationMMH)

    if let fields = frame.verticalCloudFields {
      result.appendUInt64(1)
      result.appendFloatArray(fields.cloudCover700)
      result.appendFloatArray(fields.cloudCover500)
      result.appendFloatArray(fields.cloudCover300)
      result.appendFloatArray(fields.relativeHumidity700)
      result.appendFloatArray(fields.relativeHumidity500)
      result.appendFloatArray(fields.relativeHumidity300)
      result.appendFloatArray(fields.verticalVelocity700)
      result.appendFloatArray(fields.verticalVelocity500)
      result.appendFloatArray(fields.verticalVelocity300)
      result.appendFloatArray(fields.uWind700)
      result.appendFloatArray(fields.uWind500)
      result.appendFloatArray(fields.uWind300)
      result.appendFloatArray(fields.vWind700)
      result.appendFloatArray(fields.vWind500)
      result.appendFloatArray(fields.vWind300)
      result.appendFloatArray(fields.temperature700)
      result.appendFloatArray(fields.temperature500)
      result.appendFloatArray(fields.temperature300)
    } else {
      result.appendUInt64(0)
    }

    if let fields = frame.synopticFields {
      result.appendUInt64(1)
      result.appendOptionalFloatArray(fields.meanSeaLevelPressureHPa)
      result.appendOptionalFloatArray(fields.geopotentialHeight500M)
      result.appendOptionalFloatArray(fields.temperature850K)
      result.appendOptionalFloatArray(fields.relativeHumidity700)
      result.appendOptionalFloatArray(fields.uWind300)
      result.appendOptionalFloatArray(fields.vWind300)
      result.appendOptionalFloatArray(fields.verticalVelocity500)
    } else {
      result.appendUInt64(0)
    }
    return result
  }

  private static func decodeFrame(from url: URL) throws -> RegionalWeatherFrame {
    let data = try Data(contentsOf: url, options: [.mappedIfSafe])
    var cursor = FrameCursor(data: data)
    guard try cursor.readData(count: magic.count) == magic else {
      throw CacheError.invalidFormat
    }
    let headerLength = try cursor.readUInt64()
    guard headerLength <= UInt64(Int.max) else { throw CacheError.invalidFormat }
    let header = try JSONDecoder().decode(
      FrameHeader.self,
      from: cursor.readData(count: Int(headerLength))
    )
    let expectedCount = header.width * header.height
    guard expectedCount > 0 else { throw CacheError.invalidFormat }

    let totalCloud = try cursor.readFloatArray()
    let lowCloud = try cursor.readFloatArray()
    let middleCloud = try cursor.readFloatArray()
    let highCloud = try cursor.readFloatArray()
    let precipitation = try cursor.readFloatArray()
    guard [totalCloud, lowCloud, middleCloud, highCloud, precipitation]
      .allSatisfy({ $0.count == expectedCount }) else {
      throw CacheError.invalidFormat
    }

    let verticalFields: RegionalVerticalCloudFields?
    if try cursor.readUInt64() == 1 {
      verticalFields = RegionalVerticalCloudFields(
        cloudCover700: try cursor.readFloatArray(),
        cloudCover500: try cursor.readFloatArray(),
        cloudCover300: try cursor.readFloatArray(),
        relativeHumidity700: try cursor.readFloatArray(),
        relativeHumidity500: try cursor.readFloatArray(),
        relativeHumidity300: try cursor.readFloatArray(),
        verticalVelocity700: try cursor.readFloatArray(),
        verticalVelocity500: try cursor.readFloatArray(),
        verticalVelocity300: try cursor.readFloatArray(),
        uWind700: try cursor.readFloatArray(),
        uWind500: try cursor.readFloatArray(),
        uWind300: try cursor.readFloatArray(),
        vWind700: try cursor.readFloatArray(),
        vWind500: try cursor.readFloatArray(),
        vWind300: try cursor.readFloatArray(),
        temperature700: try cursor.readFloatArray(),
        temperature500: try cursor.readFloatArray(),
        temperature300: try cursor.readFloatArray()
      )
      guard verticalFields?.isCompatible(count: expectedCount) == true else {
        throw CacheError.invalidFormat
      }
    } else {
      verticalFields = nil
    }

    let synopticFields: RegionalSynopticFields?
    if try cursor.readUInt64() == 1 {
      synopticFields = RegionalSynopticFields(
        meanSeaLevelPressureHPa: try cursor.readOptionalFloatArray(),
        geopotentialHeight500M: try cursor.readOptionalFloatArray(),
        temperature850K: try cursor.readOptionalFloatArray(),
        relativeHumidity700: try cursor.readOptionalFloatArray(),
        uWind300: try cursor.readOptionalFloatArray(),
        vWind300: try cursor.readOptionalFloatArray(),
        verticalVelocity500: try cursor.readOptionalFloatArray()
      )
    } else {
      synopticFields = nil
    }

    return RegionalWeatherFrame(
      forecastHour: header.forecastHour,
      validTime: header.validTime,
      width: header.width,
      height: header.height,
      latitudeFirst: header.latitudeFirst,
      longitudeFirst: header.longitudeFirst,
      latitudeLast: header.latitudeLast,
      longitudeLast: header.longitudeLast,
      latitudeIncrement: header.latitudeIncrement,
      longitudeIncrement: header.longitudeIncrement,
      cloudLayerMode: header.cloudLayerMode,
      totalCloud: totalCloud,
      lowCloud: lowCloud,
      middleCloud: middleCloud,
      highCloud: highCloud,
      precipitationMMH: precipitation,
      verticalCloudFields: verticalFields,
      synopticFields: synopticFields
    )
  }

  private static func loadMetadataIfPresent(in runDirectory: URL) -> SeriesMetadata? {
    let url = runDirectory.appendingPathComponent("metadata.plist")
    guard let data = try? Data(contentsOf: url),
          let metadata = try? PropertyListDecoder().decode(SeriesMetadata.self, from: data),
          metadata.version == formatVersion else {
      return nil
    }
    return metadata
  }

  private static func modelDirectory(
    for model: RegionalForecastModel,
    creates: Bool
  ) throws -> URL {
    guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else {
      throw CacheError.missingCacheDirectory
    }
    let directory = caches
      .appendingPathComponent("RegionalDecodedSeries", isDirectory: true)
      .appendingPathComponent("v\(formatVersion)", isDirectory: true)
      .appendingPathComponent(model.rawValue, isDirectory: true)
    if creates {
      try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }
    return directory
  }

  private static func runIdentifier(for series: RegionalWeatherSeries) -> String {
    "\(Int(series.runDate.timeIntervalSince1970))_\(series.cycleHourUTC)"
  }

  private static func frameURL(in runDirectory: URL, forecastHour: Int) -> URL {
    runDirectory.appendingPathComponent(String(format: "f%03d.r3df", forecastHour))
  }

  private static func shouldPromoteToLatest(
    series: RegionalWeatherSeries,
    pointerURL: URL,
    modelDirectory: URL
  ) -> Bool {
    guard let data = try? Data(contentsOf: pointerURL),
          let currentName = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
          let current = loadMetadataIfPresent(
            in: modelDirectory.appendingPathComponent(currentName, isDirectory: true)
          ) else {
      return true
    }
    if series.runDate != current.runDate {
      return series.runDate > current.runDate
    }
    return series.cycleHourUTC >= current.cycleHourUTC
  }

  private static func pruneOldRuns(in modelDirectory: URL, keeping current: String) {
    guard let urls = try? FileManager.default.contentsOfDirectory(
      at: modelDirectory,
      includingPropertiesForKeys: [.contentModificationDateKey],
      options: [.skipsHiddenFiles]
    ) else { return }
    let directories = urls.filter { $0.lastPathComponent != "latest.txt" }
      .sorted {
        let first = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        let second = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        return first > second
      }
    for oldDirectory in directories.dropFirst(2) where oldDirectory.lastPathComponent != current {
      try? FileManager.default.removeItem(at: oldDirectory)
    }
  }

  private enum CacheError: Error {
    case invalidFormat
    case missingCacheDirectory
  }

  private struct FrameCursor {
    var data: Data
    var offset = 0

    mutating func readUInt64() throws -> UInt64 {
      let byteCount = MemoryLayout<UInt64>.size
      guard offset + byteCount <= data.count else { throw CacheError.invalidFormat }
      var value: UInt64 = 0
      _ = withUnsafeMutableBytes(of: &value) { destination in
        data.copyBytes(to: destination, from: offset..<(offset + byteCount))
      }
      offset += byteCount
      return UInt64(littleEndian: value)
    }

    mutating func readData(count: Int) throws -> Data {
      guard count >= 0, offset + count <= data.count else { throw CacheError.invalidFormat }
      let result = data.subdata(in: offset..<(offset + count))
      offset += count
      return result
    }

    mutating func readFloatArray() throws -> [Float] {
      let count = try readUInt64()
      guard count != UInt64.max, count <= UInt64(Int.max) else { throw CacheError.invalidFormat }
      return try readFloatArray(count: Int(count))
    }

    mutating func readOptionalFloatArray() throws -> [Float]? {
      let count = try readUInt64()
      if count == UInt64.max { return nil }
      guard count <= UInt64(Int.max) else { throw CacheError.invalidFormat }
      return try readFloatArray(count: Int(count))
    }

    private mutating func readFloatArray(count: Int) throws -> [Float] {
      let byteCount = count.multipliedReportingOverflow(by: MemoryLayout<Float>.size)
      guard !byteCount.overflow, offset + byteCount.partialValue <= data.count else {
        throw CacheError.invalidFormat
      }
      var result = [Float](repeating: 0, count: count)
      _ = result.withUnsafeMutableBytes { destination in
        data.copyBytes(to: destination, from: offset..<(offset + byteCount.partialValue))
      }
      offset += byteCount.partialValue
      return result
    }
  }
}

private extension Data {
  mutating func appendUInt64(_ value: UInt64) {
    var littleEndian = value.littleEndian
    Swift.withUnsafeBytes(of: &littleEndian) { append(contentsOf: $0) }
  }

  mutating func appendFloatArray(_ values: [Float]) {
    appendUInt64(UInt64(values.count))
    values.withUnsafeBytes { append(contentsOf: $0) }
  }

  mutating func appendOptionalFloatArray(_ values: [Float]?) {
    guard let values else {
      appendUInt64(UInt64.max)
      return
    }
    appendFloatArray(values)
  }
}
