import Foundation

struct ForecastTrackStore {
  var loadBundledTracks: @Sendable () throws -> [ForecastTrack]
  var loadRemoteTracks: @Sendable (URL) async throws -> [ForecastTrack]
  var loadCachedTracks: @Sendable () throws -> [ForecastTrack]
  var saveCachedTracks: @Sendable ([ForecastTrack]) throws -> Void

  static let live = ForecastTrackStore(
    loadBundledTracks: {
      guard let url = Bundle.main.url(forResource: "SampleForecastTracks", withExtension: "json") else {
        return ForecastTrack.previewTracks
      }

      let data = try Data(contentsOf: url)
      return try ForecastTrackRemoteDecoder.decodeTracks(from: data, sourceURL: url)
    },
    loadRemoteTracks: { url in
      var request = URLRequest(url: url)
      request.timeoutInterval = 12
      request.cachePolicy = .reloadRevalidatingCacheData

      let (data, response) = try await URLSession.shared.data(for: request)
      if let httpResponse = response as? HTTPURLResponse,
         !(200...299).contains(httpResponse.statusCode) {
        throw ForecastTrackStoreError.badStatus(httpResponse.statusCode)
      }

      return try ForecastTrackRemoteDecoder.decodeTracks(from: data, sourceURL: url)
    },
    loadCachedTracks: {
      let url = try cacheURL()
      let data = try Data(contentsOf: url)
      let decoder = JSONDecoder()
      decoder.dateDecodingStrategy = .iso8601
      let bundle = try decoder.decode(ForecastTrackBundle.self, from: data)
      return bundle.tracks
    },
    saveCachedTracks: { tracks in
      guard !tracks.isEmpty else {
        return
      }
      let url = try cacheURL()
      try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      let encoder = JSONEncoder()
      encoder.dateEncodingStrategy = .iso8601
      let bundle = ForecastTrackBundle(stormId: "latest", generatedAt: Date(), tracks: tracks)
      let data = try encoder.encode(bundle)
      try data.write(to: url, options: [.atomic])
    }
  )
}

struct ForecastTrackCacheStatus: Equatable {
  var trackCount: Int
  var generatedAt: Date?
  var modifiedAt: Date?
  var fileSize: Int64

  var hasCache: Bool {
    trackCount > 0 || fileSize > 0
  }
}

extension ForecastTrackStore {
  static func cacheStatus() -> ForecastTrackCacheStatus? {
    guard let url = try? cacheURL(),
          FileManager.default.fileExists(atPath: url.path) else {
      return nil
    }

    let attributes = (try? FileManager.default.attributesOfItem(atPath: url.path)) ?? [:]
    let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
    let modifiedAt = attributes[.modificationDate] as? Date

    guard let data = try? Data(contentsOf: url) else {
      return ForecastTrackCacheStatus(trackCount: 0, generatedAt: nil, modifiedAt: modifiedAt, fileSize: fileSize)
    }

    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    guard let bundle = try? decoder.decode(ForecastTrackBundle.self, from: data) else {
      return ForecastTrackCacheStatus(trackCount: 0, generatedAt: nil, modifiedAt: modifiedAt, fileSize: fileSize)
    }

    return ForecastTrackCacheStatus(
      trackCount: bundle.tracks.count,
      generatedAt: bundle.generatedAt,
      modifiedAt: modifiedAt,
      fileSize: fileSize
    )
  }

  static func clearCache() throws {
    let url = try cacheURL()
    guard FileManager.default.fileExists(atPath: url.path) else {
      return
    }
    try FileManager.default.removeItem(at: url)
  }
}

private func cacheURL() throws -> URL {
  try FileManager.default
    .url(for: .cachesDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
    .appending(path: "ForecastTrackCache.json")
}

enum ForecastTrackStoreError: LocalizedError {
  case badStatus(Int)
  case unsupportedPayload

  var errorDescription: String? {
    switch self {
    case .badStatus(let status):
      "進路線データの取得に失敗しました。HTTP \(status)"
    case .unsupportedPayload:
      "進路線データのJSON形式を読み取れませんでした。"
    }
  }
}

enum ForecastTrackRemoteDecoder {
  static func decodeTracks(from data: Data, sourceURL: URL) throws -> [ForecastTrack] {
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    if let bundle = try? decoder.decode(ForecastTrackBundle.self, from: data) {
      return bundle.tracks
    }

    if let tracks = try? AutoTrackCompareParser(data: data, sourceURL: sourceURL).parseTracks(),
       !tracks.isEmpty {
      return tracks
    }

    throw ForecastTrackStoreError.unsupportedPayload
  }
}

private struct AutoTrackCompareParser {
  var data: Data
  var sourceURL: URL

  func parseTracks() throws -> [ForecastTrack] {
    let object = try JSONSerialization.jsonObject(with: data)
    guard let root = object as? NSDictionary,
          let rows = root["rows"] as? [NSDictionary] else {
      return []
    }

    let createdAt = (root["created_at"] as? String).flatMap(Self.parseDate)
    return rows.compactMap { row in
      guard let model = row["model"] as? String,
            let preview = row["track_preview"] as? [NSDictionary] else {
        return nil
      }

      let points = preview.compactMap { point -> ForecastTrackPoint? in
        guard let latitude = Self.double(point["center_lat"]),
              let longitude = Self.double(point["center_lon"]),
              (-90...90).contains(latitude),
              (-180...180).contains(longitude) else {
          return nil
        }
        let lead = Self.int(point["lead_hours"])
        let label = lead.map { $0 == 0 ? "現在" : "+\($0)h" } ?? "修正位置"
        return ForecastTrackPoint(label: label, latitude: latitude, longitude: longitude)
      }

      guard !points.isEmpty else {
        return nil
      }

      return ForecastTrack(
        id: "auto-\(Self.slug(model))",
        name: model,
        family: Self.family(for: model),
        source: "自動進路比較: \(sourceURL.host() ?? sourceURL.absoluteString)",
        runLabel: Self.runLabel(from: model),
        updatedAt: createdAt,
        points: points
      )
    }
  }

  private static func family(for model: String) -> TrackFamily {
    let lower = model.lowercased()
    if lower.contains("jma") || lower.contains("gsm") || lower.contains("msm") {
      return .jma
    }
    if lower.contains("ecmwf") || lower.contains("ifs") || lower.contains("aifs") || lower.contains("eps") {
      return .ecmwf
    }
    if lower.contains("gfs") || lower.contains("gefs") || lower.contains("hgefs") {
      return .gfs
    }
    return .other
  }

  private static func runLabel(from model: String) -> String? {
    let pattern = #"(\d{8})\s+(\d{2})Z"#
    guard let regex = try? NSRegularExpression(pattern: pattern),
          let match = regex.firstMatch(in: model, range: NSRange(model.startIndex..<model.endIndex, in: model)),
          match.numberOfRanges >= 3,
          let dateRange = Range(match.range(at: 1), in: model),
          let cycleRange = Range(match.range(at: 2), in: model) else {
      return nil
    }
    return "\(model[dateRange]) \(model[cycleRange])Z"
  }

  private static func slug(_ value: String) -> String {
    value
      .lowercased()
      .replacingOccurrences(of: #"[^a-z0-9]+"#, with: "-", options: .regularExpression)
      .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
  }

  private static func double(_ value: Any?) -> Double? {
    if let number = value as? NSNumber {
      return number.doubleValue
    }
    if let string = value as? String {
      return Double(string)
    }
    return nil
  }

  private static func int(_ value: Any?) -> Int? {
    if let number = value as? NSNumber {
      return number.intValue
    }
    if let string = value as? String {
      return Int(string)
    }
    return nil
  }

  private static func parseDate(_ value: String) -> Date? {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = formatter.date(from: value) {
      return date
    }
    formatter.formatOptions = [.withInternetDateTime]
    return formatter.date(from: value)
  }
}
