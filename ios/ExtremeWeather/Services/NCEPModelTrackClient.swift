import Foundation

struct NCEPModelTrackClient {
  var fetchTracks: @Sendable (String) async throws -> [ForecastTrack]

  static let live = NCEPModelTrackClient(
    fetchTracks: { presetID in
      let cycle = try await NCEPTCVitalsSource.live.fetchLatest()
      let fixes = NCEPTCVitalsParser(text: cycle.text, cycleDate: cycle.date, cycleHour: cycle.hour).parseFixes()
      let wpacFixes = fixes.filter { $0.stormID.uppercased().hasSuffix("W") }
      guard !wpacFixes.isEmpty else {
        throw NCEPModelTrackError.noActiveCenters
      }

      return wpacFixes.map { fix in
        let namePrefix: String
        let trackIDPrefix: String
        switch presetID {
        case "gefs":
          namePrefix = "GEFS/HGEFS初期中心"
          trackIDPrefix = "ncep-gefs-seed"
        default:
          namePrefix = "GFS初期中心"
          trackIDPrefix = "ncep-gfs-seed"
        }

        return ForecastTrack(
          id: "\(trackIDPrefix)-\(fix.stormID.lowercased())",
          name: "\(namePrefix) \(fix.stormID) \(fix.name.capitalized)",
          family: .gfs,
          source: "NCEP GFS TCVitalsの初期中心。予想線には軽量進路バンドルまたはGRIB由来の自動進路データが必要です。",
          runLabel: "\(cycle.date) \(cycle.hour)Z",
          updatedAt: fix.validAt,
          points: [
            ForecastTrackPoint(label: "初期位置", latitude: fix.latitude, longitude: fix.longitude)
          ]
        )
      }
    }
  )
}

private struct NCEPTCVitalsSource {
  var fetchLatest: @Sendable () async throws -> NCEPTCVitalsCycle

  static let live = NCEPTCVitalsSource(
    fetchLatest: {
      let candidates = cycleCandidates(from: Date())
      for candidate in candidates {
        guard let url = URL(string: "https://nomads.ncep.noaa.gov/pub/data/nccf/com/gfs/prod/gfs.\(candidate.date)/\(candidate.hour)/atmos/gfs.t\(candidate.hour)z.syndata.tcvitals.tm00") else {
          continue
        }
        do {
          var request = URLRequest(url: url)
          request.timeoutInterval = 12
          request.cachePolicy = .reloadRevalidatingCacheData
          request.setValue("ExtremeWeather-iOS/0.1", forHTTPHeaderField: "User-Agent")
          let (data, response) = try await URLSession.shared.data(for: request)
          if let httpResponse = response as? HTTPURLResponse,
             !(200...299).contains(httpResponse.statusCode) {
            continue
          }
          let text = String(decoding: data, as: UTF8.self)
          guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            continue
          }
          return NCEPTCVitalsCycle(date: candidate.date, hour: candidate.hour, text: text)
        } catch {
          continue
        }
      }
      throw NCEPModelTrackError.noRecentVitals
    }
  )

  private static func cycleCandidates(from now: Date) -> [(date: String, hour: String)] {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt

    let currentHour = calendar.component(.hour, from: now)
    let flooredHour = (currentHour / 6) * 6
    guard let cycleStart = calendar.date(bySettingHour: flooredHour, minute: 0, second: 0, of: now) else {
      return []
    }

    let dateFormatter = DateFormatter()
    dateFormatter.locale = Locale(identifier: "en_US_POSIX")
    dateFormatter.timeZone = calendar.timeZone
    dateFormatter.dateFormat = "yyyyMMdd"

    var out: [(date: String, hour: String)] = []
    for offset in stride(from: 0, through: 48, by: 6) {
      guard let date = calendar.date(byAdding: .hour, value: -offset, to: cycleStart) else {
        continue
      }
      let hour = calendar.component(.hour, from: date)
      out.append((dateFormatter.string(from: date), String(format: "%02d", hour)))
    }
    return out
  }
}

private struct NCEPTCVitalsCycle {
  var date: String
  var hour: String
  var text: String
}

private struct NCEPTCVitalsFix {
  var stormID: String
  var name: String
  var latitude: Double
  var longitude: Double
  var validAt: Date?
}

private struct NCEPTCVitalsParser {
  var text: String
  var cycleDate: String
  var cycleHour: String

  func parseFixes() -> [NCEPTCVitalsFix] {
    text
      .split(whereSeparator: \.isNewline)
      .compactMap { parseLine(String($0)) }
  }

  private func parseLine(_ line: String) -> NCEPTCVitalsFix? {
    let fields = line.split(separator: " ").map(String.init)
    guard fields.count >= 7,
          let latitude = parseCoordinate(fields[5], positiveHemisphere: "N"),
          let longitude = parseCoordinate(fields[6], positiveHemisphere: "E") else {
      return nil
    }

    return NCEPTCVitalsFix(
      stormID: fields[1],
      name: fields[2],
      latitude: latitude,
      longitude: longitude,
      validAt: validDate(ymd: fields[3], hhmm: fields[4])
    )
  }

  private func parseCoordinate(_ token: String, positiveHemisphere: Character) -> Double? {
    guard let hemisphere = token.last,
          let raw = Double(token.dropLast()) else {
      return nil
    }
    let value = raw / 10.0
    return hemisphere == positiveHemisphere ? value : -value
  }

  private func validDate(ymd: String, hhmm: String) -> Date? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMddHHmm"
    return formatter.date(from: ymd + hhmm)
  }
}

enum NCEPModelTrackError: LocalizedError {
  case noRecentVitals
  case noActiveCenters

  var errorDescription: String? {
    switch self {
    case .noRecentVitals:
      "NCEPの最新TCVitalsを取得できませんでした。"
    case .noActiveCenters:
      "NCEP TCVitalsには現在のWPAC中心候補がありませんでした。"
    }
  }
}
