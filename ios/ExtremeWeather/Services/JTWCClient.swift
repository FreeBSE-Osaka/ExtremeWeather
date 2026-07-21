import Foundation

struct JTWCClient {
  var fetchStorms: @Sendable () async throws -> [StormSummary]
  var fetchForecastTracks: @Sendable () async throws -> [ForecastTrack]
  var fetchDevelopmentOutlooks: @Sendable () async throws -> [JTWCDevelopmentOutlook]

  static let live = JTWCClient(
    fetchStorms: {
      let text = try await JTWCClient.fetchText(from: JTWCSource.abpwURL)
      let parser = JTWCTextParser(text: text, now: Date())
      var storms = parser.parseStormSummaries()
      for stormId in parser.activeWarningStormIds() {
        guard let url = JTWCSource.warning(stormId: stormId).url else {
          continue
        }
        do {
          let warningText = try await JTWCClient.fetchText(from: url)
          if let warningSummary = JTWCTextParser(text: warningText, now: Date()).parseWarningSummary(stormId: stormId) {
            storms.removeAll { $0.id == warningSummary.id }
            storms.insert(warningSummary, at: 0)
          }
        } catch {
          continue
        }
      }
      // An empty official feed means there is no current item to publish.
      // Never substitute the bundled historical preview into the live monitor.
      return storms
    },
    fetchForecastTracks: {
      let abpw = try await JTWCClient.fetchText(from: JTWCSource.abpwURL)
      let parser = JTWCTextParser(text: abpw, now: Date())
      let stormIds = parser.activeWarningStormIds()

      var tracks: [ForecastTrack] = []
      for stormId in stormIds {
        guard let url = JTWCSource.warning(stormId: stormId).url else {
          continue
        }
        do {
          let warningText = try await JTWCClient.fetchText(from: url)
          if let track = JTWCTextParser(text: warningText, now: Date()).parseWarningTrack(stormId: stormId) {
            tracks.append(track)
          }
        } catch {
          continue
        }
      }

      return tracks.isEmpty ? try ForecastTrackStore.live.loadBundledTracks() : tracks
    },
    fetchDevelopmentOutlooks: {
      let text = try await JTWCClient.fetchText(from: JTWCSource.abpwURL)
      let outlooks = JTWCTextParser(text: text, now: Date()).parseDevelopmentOutlooks()
      return await JTWCDevelopmentHistoryStore.shared.recordAndEnrich(outlooks)
    }
  )

  private static func fetchText(from url: URL) async throws -> String {
    var request = URLRequest(url: url)
    request.timeoutInterval = 15
    request.cachePolicy = .reloadRevalidatingCacheData
    request.setValue("ExtremeWeather-iOS/0.1", forHTTPHeaderField: "User-Agent")

    let (data, response) = try await URLSession.shared.data(for: request)
    if let httpResponse = response as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
      throw JTWCClientError.badStatus(httpResponse.statusCode)
    }

    return String(decoding: data, as: UTF8.self)
  }
}

enum JTWCDevelopmentLikelihood: Int, Codable, CaseIterable, Comparable, Sendable {
  case low = 1
  case medium = 2
  case high = 3

  static func < (lhs: Self, rhs: Self) -> Bool { lhs.rawValue < rhs.rawValue }

  var title: String {
    switch self {
    case .low: return "Low"
    case .medium: return "Medium"
    case .high: return "High"
    }
  }

  var japaneseTitle: String {
    switch self {
    case .low: return "低"
    case .medium: return "中"
    case .high: return "高"
    }
  }
}

enum JTWCDevelopmentSystemKind: String, Codable, Sendable {
  case tropicalDisturbance
  case subtropicalSystem

  var title: String {
    switch self {
    case .tropicalDisturbance: return "熱帯擾乱"
    case .subtropicalSystem: return "亜熱帯擾乱"
    }
  }
}

struct JTWCDevelopmentChange: Codable, Equatable, Sendable {
  var previousLikelihood: JTWCDevelopmentLikelihood
  var hours: Double
  var distanceKM: Double
  var bearingDegrees: Double

  var isApproximately24Hours: Bool { (18...30).contains(hours) }
}

struct JTWCDevelopmentOutlook: Identifiable, Codable, Equatable, Sendable {
  var investID: String
  var kind: JTWCDevelopmentSystemKind
  var likelihood: JTWCDevelopmentLikelihood
  var latitude: Double
  var longitude: Double
  var previousLatitude: Double?
  var previousLongitude: Double?
  var minimumWindKT: Int?
  var maximumWindKT: Int?
  var pressureHPa: Int?
  var issuedAt: Date
  var fetchedAt: Date
  var hasFormationAlertReference: Bool
  var change24Hours: JTWCDevelopmentChange? = nil

  var id: String { "jtwc-\(investID.lowercased())" }
}

enum JTWCSource {
  case abpw
  case warning(stormId: String)

  static let abpwURL = URL(string: "https://www.metoc.navy.mil/jtwc/products/abpwweb.txt")!

  var url: URL? {
    switch self {
    case .abpw:
      return JTWCSource.abpwURL
    case .warning(let stormId):
      let yearSuffix = Calendar(identifier: .gregorian).component(.year, from: Date()) % 100
      let number = stormId.uppercased().replacingOccurrences(of: "W", with: "")
      return URL(string: String(format: "https://www.metoc.navy.mil/jtwc/products/wp%02d%02dweb.txt", Int(number) ?? 0, yearSuffix))
    }
  }
}

enum JTWCClientError: LocalizedError {
  case badStatus(Int)

  var errorDescription: String? {
    switch self {
    case .badStatus(let status):
      "JTWC資料の取得に失敗しました。HTTP \(status)"
    }
  }
}

struct JTWCTextParser {
  var text: String
  var now: Date

  private var upperText: String { text.uppercased() }

  func parseStormSummaries() -> [StormSummary] {
    parseActiveCyclones() + parseDevelopmentOutlooks().map { outlook in
      StormSummary(
        id: outlook.id,
        displayName: "\(outlook.kind.title) \(outlook.investID)",
        basin: "WPAC",
        officialStatus: .invest,
        latitude: outlook.latitude,
        longitude: outlook.longitude,
        centralPressureHPa: outlook.pressureHPa,
        maximumWindMS: outlook.maximumWindKT.map { Int((Double($0) * 0.514444).rounded()) },
        movement: nil,
        publicHeadline: "米軍合同台風警報センターABPWの24時間発達可能性: \(outlook.likelihood.japaneseTitle)",
        updatedAt: outlook.issuedAt,
        riskTags: [.modelSpread, .rapidChange]
      )
    }
  }

  func parseDevelopmentOutlooks() -> [JTWCDevelopmentOutlook] {
    let pattern = #"(?s)(?:THE\s+)?AREA\s+OF\s+CONVECTION\s+\(INVEST\s+([0-9]{2}W)\)(.*?THE\s+POTENTIAL\s+FOR\s+THE\s+DEVELOPMENT\s+OF\s+A\s+SIGNIFICANT\s+TROPICAL\s+CYCLONE\s+WITHIN\s+THE\s+NEXT\s+24\s+HOURS\s+(?:REMAINS|IS)\s+(LOW|MEDIUM|HIGH))\."#
    return upperText.matches(of: pattern).compactMap { match in
      guard let investID = match.captures[safe: 0],
            let body = match.captures[safe: 1],
            let likelihoodText = match.captures[safe: 2],
            let likelihood = developmentLikelihood(likelihoodText) else {
        return nil
      }
      let coordinates = developmentCoordinates(in: body)
      guard let current = coordinates.last else { return nil }
      let previous = coordinates.count > 1 ? coordinates.first : nil
      let wind = developmentWindRange(in: body)
      let pressure = firstInt(
        for: #"MINIMUM\s+(?:SEA\s+LEVEL\s+)?PRESSURE\s+IS\s+ESTIMATED\s+TO\s+BE\s+NEAR\s+([0-9]+)\s+MB"#,
        in: body
      )
      return JTWCDevelopmentOutlook(
        investID: investID,
        kind: body.contains("SUBTROPICAL") ? .subtropicalSystem : .tropicalDisturbance,
        likelihood: likelihood,
        latitude: current.latitude,
        longitude: current.longitude,
        previousLatitude: previous?.latitude,
        previousLongitude: previous?.longitude,
        minimumWindKT: wind?.minimum,
        maximumWindKT: wind?.maximum,
        pressureHPa: pressure,
        issuedAt: productIssuedAt() ?? now,
        fetchedAt: now,
        hasFormationAlertReference: body.contains("SEE REF") || body.contains("FORMATION ALERT")
      )
    }
  }

  func activeWarningStormIds() -> [String] {
    var ids: [String] = []
    let pattern = #"(?:TROPICAL DEPRESSION|TROPICAL STORM|TYPHOON)\s+([0-9]{2}W)"#
    for match in upperText.matches(of: pattern) {
      if let id = match.firstCapture, !ids.contains(id) {
        ids.append(id)
      }
    }
    return ids
  }

  func parseWarningTrack(stormId: String) -> ForecastTrack? {
    let name = warningName(stormId: stormId)
    var points: [ForecastTrackPoint] = []

    if let current = firstCoordinate(after: "WARNING POSITION:") ?? firstCoordinate(after: "REPEAT POSIT:") {
      points.append(ForecastTrackPoint(label: "現在", latitude: current.latitude, longitude: current.longitude))
    }

    let forecastPattern = #"(?m)^\s*(\d{1,3})\s+HRS,\s+VALID\s+AT:\s*\n\s*\d{6}Z\s+---\s+(?:NEAR\s+)?([0-9.]+)([NS])\s+([0-9.]+)([EW])"#
    for match in upperText.matches(of: forecastPattern) {
      guard let hourText = match.captures[safe: 0],
            let latitudeText = match.captures[safe: 1],
            let latitudeHemisphere = match.captures[safe: 2],
            let longitudeText = match.captures[safe: 3],
            let longitudeHemisphere = match.captures[safe: 4],
            let latitude = Double(latitudeText),
            let longitude = Double(longitudeText) else {
        continue
      }
      points.append(
        ForecastTrackPoint(
          label: "+\(hourText)h",
          latitude: latitude * (latitudeHemisphere == "S" ? -1 : 1),
          longitude: longitude * (longitudeHemisphere == "W" ? -1 : 1)
        )
      )
    }

    guard points.count >= 2 else {
      return nil
    }

    return ForecastTrack(
      id: "jtwc-\(stormId.lowercased())",
      name: name,
      family: .official,
      source: "JTWC警報",
      runLabel: productTimeLabel(),
      updatedAt: now,
      points: points
    )
  }

  func parseWarningSummary(stormId: String) -> StormSummary? {
    let name = warningName(stormId: stormId)
    let kind = warningKind(stormId: stormId)
    let position = firstCoordinate(after: "WARNING POSITION:") ?? firstCoordinate(after: "REPEAT POSIT:")
    let windKT = firstDouble(for: #"MAX\s+SUSTAINED\s+WINDS\s+-\s+([0-9]+)\s+KT"#)
    let pressure = firstInt(for: #"MINIMUM\s+CENTRAL\s+PRESSURE\s+AT\s+\d{6}Z\s+IS\s+([0-9]+)\s+MB"#)

    guard position != nil || windKT != nil else {
      return nil
    }

    let status: OfficialStatus = kind.contains("TYPHOON") ? .typhoon : kind.contains("STORM") ? .tropicalStorm : .tropicalDepression
    return StormSummary(
      id: "jtwc-\(stormId.lowercased())",
      displayName: "\(internationalStormTitle(kind: kind, status: status)) \(name)",
      basin: "WPAC",
      officialStatus: status,
      latitude: position?.latitude,
      longitude: position?.longitude,
      centralPressureHPa: pressure,
      maximumWindMS: windKT.map { Int(($0 * 0.514444).rounded()) },
      movement: warningMovementText(),
      publicHeadline: "米軍合同台風警報センターの警報本文に基づく最新の公式監視対象です。",
      updatedAt: now,
      riskTags: [.marine, .rapidChange]
    )
  }

  private func parseActiveCyclones() -> [StormSummary] {
    var storms: [StormSummary] = []
    let pattern = #"(?s)\(\d+\)\s+AT\s+(\d{2}[A-Z]{3}\d{2})\s+(\d{4})Z,\s+(TROPICAL DEPRESSION|TROPICAL STORM|SEVERE TROPICAL STORM|TYPHOON|SUPER TYPHOON)\s+([0-9]{2}W).*?LOCATED\s+NEAR\s+([0-9.]+)([NS])\s+([0-9.]+)([EW]).*?MAXIMUM\s+SUSTAINED\s+SURFACE\s+WINDS\s+WERE\s+ESTIMATED\s+AT\s+([0-9]+)\s+KNOTS"#
    for match in upperText.matches(of: pattern) {
      guard let kind = match.captures[safe: 2],
            let stormId = match.captures[safe: 3],
            let latitudeText = match.captures[safe: 4],
            let latitudeHemisphere = match.captures[safe: 5],
            let longitudeText = match.captures[safe: 6],
            let longitudeHemisphere = match.captures[safe: 7],
            let windText = match.captures[safe: 8],
            let latitude = Double(latitudeText),
            let longitude = Double(longitudeText),
            let windKT = Double(windText) else {
        continue
      }

      let status: OfficialStatus = kind.contains("TYPHOON") ? .typhoon : kind.contains("STORM") ? .tropicalStorm : .tropicalDepression
      storms.append(
        StormSummary(
          id: "jtwc-\(stormId.lowercased())",
          displayName: "\(internationalStormTitle(kind: kind, status: status)) \(stormId)",
          basin: "WPAC",
          officialStatus: status,
          latitude: latitude * (latitudeHemisphere == "S" ? -1 : 1),
          longitude: longitude * (longitudeHemisphere == "W" ? -1 : 1),
          centralPressureHPa: nil,
          maximumWindMS: Int((windKT * 0.514444).rounded()),
          movement: movementText(),
          publicHeadline: "米軍合同台風警報センターのABPWに基づく公式監視対象です。",
          updatedAt: now,
          riskTags: [.marine, .rapidChange]
        )
      )
    }
    return storms
  }

  private func warningName(stormId: String) -> String {
    stormId.uppercased()
  }

  private func developmentLikelihoodTitle(_ value: String) -> String {
    switch value.uppercased() {
    case "LOW":
      return "低"
    case "MEDIUM":
      return "中"
    case "HIGH":
      return "高"
    default:
      return value
    }
  }

  private func developmentLikelihood(_ value: String) -> JTWCDevelopmentLikelihood? {
    switch value.uppercased() {
    case "LOW": return .low
    case "MEDIUM": return .medium
    case "HIGH": return .high
    default: return nil
    }
  }

  private func developmentCoordinates(in body: String) -> [(latitude: Double, longitude: Double)] {
    let pattern = #"(?:PREVIOUSLY\s+LOCATED|IS\s+NOW\s+LOCATED|IS\s+LOCATED)\s+NEAR\s+([0-9.]+)([NS])\s+([0-9.]+)([EW])"#
    return body.matches(of: pattern).compactMap { match in
      guard let latitudeText = match.captures[safe: 0],
            let latitudeHemisphere = match.captures[safe: 1],
            let longitudeText = match.captures[safe: 2],
            let longitudeHemisphere = match.captures[safe: 3],
            let latitude = Double(latitudeText),
            let longitude = Double(longitudeText) else { return nil }
      return (
        latitude * (latitudeHemisphere == "S" ? -1 : 1),
        longitude * (longitudeHemisphere == "W" ? -1 : 1)
      )
    }
  }

  private func developmentWindRange(in body: String) -> (minimum: Int, maximum: Int)? {
    let pattern = #"(?:MAXIMUM\s+SUSTAINED\s+SURFACE\s+)?WINDS\s+ARE\s+ESTIMATED\s+AT\s+([0-9]+)\s+TO\s+([0-9]+)\s+KNOTS"#
    guard let match = body.firstMatch(of: pattern),
          let minimumText = match.captures[safe: 0],
          let maximumText = match.captures[safe: 1],
          let minimum = Int(minimumText),
          let maximum = Int(maximumText) else { return nil }
    return (minimum, maximum)
  }

  private func productIssuedAt() -> Date? {
    let pattern = #"/(\d{2})(\d{2})(\d{2})Z-\d{6}Z([A-Z]{3})(\d{4})//"#
    guard let match = upperText.firstMatch(of: pattern),
          let day = match.captures[safe: 0].flatMap(Int.init),
          let hour = match.captures[safe: 1].flatMap(Int.init),
          let minute = match.captures[safe: 2].flatMap(Int.init),
          let monthText = match.captures[safe: 3],
          let year = match.captures[safe: 4].flatMap(Int.init),
          let month = Self.monthNumber(monthText) else { return nil }
    var components = DateComponents()
    components.calendar = Calendar(identifier: .gregorian)
    components.timeZone = TimeZone(secondsFromGMT: 0)
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.minute = minute
    return components.date
  }

  private static func monthNumber(_ abbreviation: String) -> Int? {
    ["JAN", "FEB", "MAR", "APR", "MAY", "JUN", "JUL", "AUG", "SEP", "OCT", "NOV", "DEC"]
      .firstIndex(of: abbreviation.uppercased())
      .map { $0 + 1 }
  }

  private func warningKind(stormId: String) -> String {
    let pattern = #"(TROPICAL DEPRESSION|TROPICAL STORM|SEVERE TROPICAL STORM|TYPHOON|SUPER TYPHOON)\s+"# + NSRegularExpression.escapedPattern(for: stormId.uppercased())
    return upperText.firstMatch(of: pattern)?.captures.first ?? "TROPICAL DEPRESSION"
  }

  private func internationalStormTitle(kind: String, status: OfficialStatus) -> String {
    if kind.contains("SUPER TYPHOON") { return "Super Typhoon" }
    if kind.contains("SEVERE TROPICAL STORM") { return "Severe Tropical Storm (STS)" }
    return status.internationalTitle
  }

  private func firstCoordinate(after marker: String) -> (latitude: Double, longitude: Double)? {
    guard let markerRange = upperText.range(of: marker) else {
      return nil
    }
    let suffix = String(upperText[markerRange.upperBound...])
    let pattern = #"([0-9.]+)([NS])\s+([0-9.]+)([EW])"#
    guard let match = suffix.firstMatch(of: pattern),
          let latitudeText = match.captures[safe: 0],
          let latitudeHemisphere = match.captures[safe: 1],
          let longitudeText = match.captures[safe: 2],
          let longitudeHemisphere = match.captures[safe: 3],
          let latitude = Double(latitudeText),
          let longitude = Double(longitudeText) else {
      return nil
    }
    return (
      latitude * (latitudeHemisphere == "S" ? -1 : 1),
      longitude * (longitudeHemisphere == "W" ? -1 : 1)
    )
  }

  private func productTimeLabel() -> String {
    let pattern = #"^[A-Z]{4}\d{2}\s+[A-Z]{4}\s+(\d{6})"#
    guard let match = upperText.firstMatch(of: pattern),
          let token = match.captures.first,
          token.count >= 4 else {
      return "JTWC最新"
    }
    let day = token.prefix(2)
    let hour = token.dropFirst(2).prefix(2)
    return "D\(day) \(hour)Z"
  }

  private func movementText() -> String? {
    let pattern = #"TRACKED\s+([A-Z-]+)\s+AT\s+([0-9]+)\s+KNOTS"#
    guard let match = upperText.firstMatch(of: pattern),
          let direction = match.captures[safe: 0],
          let speed = match.captures[safe: 1] else {
      return nil
    }
    return "\(direction.capitalized) \(speed) kt"
  }

  private func warningMovementText() -> String? {
    let pattern = #"MOVEMENT\s+PAST\s+SIX\s+HOURS\s+-\s+([0-9]+)\s+DEGREES\s+AT\s+([0-9]+)\s+KTS"#
    guard let match = upperText.firstMatch(of: pattern),
          let degrees = match.captures[safe: 0],
          let speed = match.captures[safe: 1] else {
      return movementText()
    }
    return "\(degrees)° \(speed) kt"
  }

  private func pressureNear() -> Int? {
    let pattern = #"PRESSURE\s+IS\s+ESTIMATED\s+TO\s+BE\s+NEAR\s+([0-9]+)\s+MB"#
    guard let match = upperText.firstMatch(of: pattern),
          let value = match.captures.first else {
      return nil
    }
    return Int(value)
  }

  private func firstDouble(for pattern: String) -> Double? {
    guard let value = upperText.firstMatch(of: pattern)?.captures.first else {
      return nil
    }
    return Double(value)
  }

  private func firstInt(for pattern: String) -> Int? {
    guard let value = upperText.firstMatch(of: pattern)?.captures.first else {
      return nil
    }
    return Int(value)
  }

  private func firstInt(for pattern: String, in source: String) -> Int? {
    guard let value = source.firstMatch(of: pattern)?.captures.first else { return nil }
    return Int(value)
  }
}

private extension String {
  func matches(of pattern: String) -> [RegexMatch] {
    guard let regex = try? NSRegularExpression(pattern: pattern, options: []) else {
      return []
    }
    let range = NSRange(startIndex..<endIndex, in: self)
    return regex.matches(in: self, range: range).map { match in
      RegexMatch(match: match, text: self)
    }
  }

  func firstMatch(of pattern: String) -> RegexMatch? {
    matches(of: pattern).first
  }
}

private struct RegexMatch {
  var captures: [String]

  init(match: NSTextCheckingResult, text: String) {
    captures = []
    for index in 1..<match.numberOfRanges {
      let range = match.range(at: index)
      guard range.location != NSNotFound, let stringRange = Range(range, in: text) else {
        captures.append("")
        continue
      }
      captures.append(String(text[stringRange]))
    }
  }

  var firstCapture: String? {
    captures.first { !$0.isEmpty }
  }
}

private extension Array {
  subscript(safe index: Int) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}
