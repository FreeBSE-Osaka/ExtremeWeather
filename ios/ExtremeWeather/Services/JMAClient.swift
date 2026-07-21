import Foundation

struct JMAClient {
  var fetchStorms: @Sendable () async throws -> [StormSummary]
  var fetchForecastTracks: @Sendable () async throws -> [ForecastTrack]

  static let live = JMAClient(
    fetchStorms: {
      let events = try await JMAClient.fetchTargetEvents()
      var storms: [StormSummary] = []

      for event in events where event.shouldFetchTrack {
        guard let eventId = event.eventId,
              let specURL = JMASource.specificationsURL(eventId: eventId) else {
          continue
        }

        do {
          let specData = try await JMAClient.fetchData(from: specURL)
          if let storm = JMATrackParser(data: specData, event: event, sourceKind: .specifications).parseSummary() {
            storms.append(storm)
          }
        } catch {
          continue
        }
      }

      return storms
    },
    fetchForecastTracks: {
      let events = try await JMAClient.fetchTargetEvents()
      var tracks: [ForecastTrack] = []

      for event in events where event.shouldFetchTrack {
        guard let eventId = event.eventId,
              let url = JMASource.forecastURL(eventId: eventId) else {
          continue
        }
        do {
          let forecastData = try await JMAClient.fetchData(from: url)
          if let track = JMATrackParser(data: forecastData, event: event, sourceKind: .forecast).parseTrack() {
            tracks.append(track)
            continue
          }
        } catch {
          // Fall through to specifications.json below.
        }

        guard let specURL = JMASource.specificationsURL(eventId: eventId) else {
          continue
        }
        do {
          let specData = try await JMAClient.fetchData(from: specURL)
          if let track = JMATrackParser(data: specData, event: event, sourceKind: .specifications).parseTrack() {
            tracks.append(track)
          }
        } catch {
          continue
        }
      }

      return tracks
    }
  )

  private static func fetchData(from url: URL) async throws -> Data {
    var request = URLRequest(url: url)
    request.timeoutInterval = 12
    request.cachePolicy = .reloadRevalidatingCacheData
    request.setValue("ExtremeWeather-iOS/0.1", forHTTPHeaderField: "User-Agent")
    request.setValue("application/json,*/*", forHTTPHeaderField: "Accept")

    let (data, response) = try await URLSession.shared.data(for: request)
    if let httpResponse = response as? HTTPURLResponse,
       !(200...299).contains(httpResponse.statusCode) {
      throw JMAClientError.badStatus(httpResponse.statusCode)
    }
    return data
  }

  private static func fetchTargetEvents() async throws -> [JMATyphoonEvent] {
    var events: [JMATyphoonEvent] = []

    do {
      let data = try await fetchData(from: JMASource.targetTcURL)
      let targets = try JSONDecoder().decode([JMATargetCyclone].self, from: data)
      events.append(contentsOf: targets.map(\.event))
    } catch {
      // Older JMA pages may not publish targetTc.json; fall back to information/data.
    }

    do {
      let data = try await fetchData(from: JMASource.typhoonListURL)
      let listEvents = try JSONDecoder().decode([JMATyphoonEvent].self, from: data)
      events.append(contentsOf: listEvents.filter(\.isFresh))
    } catch {
      if events.isEmpty {
        throw error
      }
    }

    if events.filter(\.isFresh).isEmpty {
      events.append(contentsOf: await scanRecentEventIDs())
    }

    return deduped(events)
  }

  private static func scanRecentEventIDs() async -> [JMATyphoonEvent] {
    let yearSuffix = Calendar(identifier: .gregorian).component(.year, from: Date()) % 100
    var out: [JMATyphoonEvent] = []

    for number in 1...30 {
      let eventID = String(format: "TC%02d%02d", yearSuffix, number)
      guard let url = JMASource.specificationsURL(eventId: eventID) else {
        continue
      }
      do {
        let data = try await fetchData(from: url)
        if let event = JMATrackParser(data: data, event: JMATyphoonEvent(eventId: eventID), sourceKind: .specifications).titleEventFallback() {
          out.append(event)
        }
      } catch {
        continue
      }
    }

    return out
  }

  private static func deduped(_ events: [JMATyphoonEvent]) -> [JMATyphoonEvent] {
    var seen = Set<String>()
    var out: [JMATyphoonEvent] = []
    for event in events {
      guard let eventId = event.eventId else {
        continue
      }
      if seen.insert(eventId).inserted {
        out.append(event)
      }
    }
    return out
  }
}

private enum JMASource {
  static let typhoonListURL = URL(string: "https://www.jma.go.jp/bosai/information/data/typhoon.json")!
  static let targetTcURL = URL(string: "https://www.jma.go.jp/bosai/typhoon/data/targetTc.json")!

  static func specificationsURL(eventId: String) -> URL? {
    URL(string: "https://www.jma.go.jp/bosai/typhoon/data/\(eventId)/specifications.json")
  }

  static func forecastURL(eventId: String) -> URL? {
    URL(string: "https://www.jma.go.jp/bosai/typhoon/data/\(eventId)/forecast.json")
  }
}

private enum JMAClientError: LocalizedError {
  case badStatus(Int)

  var errorDescription: String? {
    switch self {
    case .badStatus(let status):
      "気象庁資料の取得に失敗しました。HTTP \(status)"
    }
  }
}

private struct JMATyphoonEvent: Decodable {
  var controlTitle: String?
  var reportDatetime: String?
  var targetDatetime: String?
  var eventId: String?
  var headTitle: String?
  var category: String?
  var typhoonNumber: String?

  init(
    controlTitle: String? = nil,
    reportDatetime: String? = nil,
    targetDatetime: String? = nil,
    eventId: String? = nil,
    headTitle: String? = nil,
    category: String? = nil,
    typhoonNumber: String? = nil
  ) {
    self.controlTitle = controlTitle
    self.reportDatetime = reportDatetime
    self.targetDatetime = targetDatetime
    self.eventId = eventId
    self.headTitle = headTitle
    self.category = category
    self.typhoonNumber = typhoonNumber
  }

  var isFresh: Bool {
    let candidates = [targetDatetime, reportDatetime]
    for candidate in candidates {
      guard let candidate else {
        continue
      }
      if let date = Date.jmaParse(candidate),
         abs(date.timeIntervalSinceNow) <= 7 * 24 * 3600 {
        return true
      }
    }
    return false
  }

  var shouldFetchTrack: Bool {
    if isFresh {
      return true
    }
    // targetTc.json may occasionally omit a parseable datetime while still naming
    // the live TC event. Try the event endpoint once instead of hiding an active storm.
    return eventId?.hasPrefix("TC") == true && (controlTitle == nil || controlTitle?.contains("令和８年") == false)
  }
}

private struct JMATargetCyclone: Decodable {
  var tropicalCyclone: String
  var typhoonNumber: String?
  var category: String?
  var issue: String?

  var event: JMATyphoonEvent {
    JMATyphoonEvent(
      reportDatetime: issue,
      targetDatetime: issue,
      eventId: tropicalCyclone,
      headTitle: displayTitle,
      category: category,
      typhoonNumber: typhoonNumber
    )
  }

  private var displayTitle: String {
    if let typhoonNumber, typhoonNumber.allSatisfy(\.isNumber) {
      return "台風第\(Int(typhoonNumber.suffix(2)) ?? 0)号"
    }
    if category == "TD" {
      return "熱帯低気圧"
    }
    return tropicalCyclone
  }
}

private struct JMATrackParser {
  enum SourceKind {
    case forecast
    case specifications
  }

  var data: Data
  var event: JMATyphoonEvent
  var sourceKind: SourceKind

  func parseSummary() -> StormSummary? {
    guard let json = try? JSONSerialization.jsonObject(with: data),
          let array = json as? [NSDictionary],
          let analysis = array.first(where: { dictionary in
            if let advancedHours = dictionary["advancedHours"] as? NSNumber {
              return advancedHours.intValue == 0
            }
            if let advancedHours = dictionary["advancedHours"] as? Int {
              return advancedHours == 0
            }
            let partEN = (dictionary["part"] as? NSDictionary)?["en"] as? String
            return partEN == "Analysis"
          }),
          let coordinate = Self.coordinate(from: analysis) else {
      return nil
    }

    let title = array.first(where: { ($0["part"] as? String) == "title" })
    let issue = (title?["issue"] as? NSDictionary)?["JST"] as? String
      ?? (title?["issue"] as? NSDictionary)?["UTC"] as? String
      ?? event.reportDatetime
    let category = ((analysis["category"] as? NSDictionary)?["en"] as? String)
      ?? ((title?["category"] as? NSDictionary)?["en"] as? String)
      ?? event.category
    let status = Self.officialStatus(from: category)
    let sustainedMS = Self.intValue((analysis["maximumWind"] as? NSDictionary)?
      .value(forKeyPath: "sustained.m/s"))
    let pressure = Self.intValue(analysis["pressure"])
    let location = analysis["location"] as? String
    let course = analysis["course"] as? String
    let speed = Self.movementSpeed(from: analysis["speed"] as? NSDictionary)
    let movement = [course, speed].compactMap { $0 }.joined(separator: " ")

    return StormSummary(
      id: "jma-\(event.eventId ?? UUID().uuidString)",
      displayName: displayName(from: json),
      basin: "WPAC",
      officialStatus: status,
      latitude: coordinate.latitude,
      longitude: coordinate.longitude,
      centralPressureHPa: pressure,
      maximumWindMS: sustainedMS,
      movement: movement.isEmpty ? location : movement,
      publicHeadline: "気象庁公式台風情報に基づく最新の監視対象です。",
      updatedAt: issue.flatMap(Date.jmaParse) ?? Date(),
      riskTags: Self.riskTags(for: status, windMS: sustainedMS)
    )
  }

  func parseTrack() -> ForecastTrack? {
    guard let json = try? JSONSerialization.jsonObject(with: data),
          let points = Self.extractPoints(from: json),
          points.count >= 2 else {
      return nil
    }

    return ForecastTrack(
      id: "jma-\(event.eventId ?? UUID().uuidString)",
      name: displayName(from: json),
      family: .jma,
      source: "気象庁公式",
      runLabel: event.reportDatetime.map { Self.shortLabel(from: $0) },
      updatedAt: event.reportDatetime.flatMap(Date.jmaParse),
      points: points
    )
  }

  func titleEventFallback() -> JMATyphoonEvent? {
    guard let json = try? JSONSerialization.jsonObject(with: data),
          let array = json as? [NSDictionary],
          let title = array.first(where: { ($0["part"] as? String) == "title" }) else {
      return nil
    }
    let issue = (title["issue"] as? NSDictionary)?["JST"] as? String
      ?? (title["issue"] as? NSDictionary)?["UTC"] as? String
    let category = (title["category"] as? NSDictionary)?["en"] as? String
    let nameJP = (title["name"] as? NSDictionary)?["jp"] as? String
    let typhoonNumber = title["typhoonNumber"] as? String
    return JMATyphoonEvent(
      reportDatetime: issue,
      targetDatetime: issue,
      eventId: event.eventId,
      headTitle: nameJP ?? event.eventId,
      category: category,
      typhoonNumber: typhoonNumber
    )
  }

  private static func extractPoints(from json: Any) -> [ForecastTrackPoint]? {
    var points: [ForecastTrackPoint] = []
    walk(json) { dictionary in
      guard let coordinate = coordinate(from: dictionary) else {
        return
      }
      let label = label(from: dictionary) ?? (points.isEmpty ? "現在" : "+\(points.count * 24)h")
      let point = ForecastTrackPoint(label: label, latitude: coordinate.latitude, longitude: coordinate.longitude)
      if !points.contains(where: { abs($0.latitude - point.latitude) < 0.01 && abs($0.longitude - point.longitude) < 0.01 }) {
        points.append(point)
      }
    }
    return points.isEmpty ? nil : points
  }

  private static func walk(_ value: Any, visit: (NSDictionary) -> Void) {
    if let dictionary = value as? NSDictionary {
      visit(dictionary)
      for child in dictionary.allValues {
        walk(child, visit: visit)
      }
    } else if let array = value as? [Any] {
      for child in array {
        walk(child, visit: visit)
      }
    }
  }

  private static func coordinate(from dictionary: NSDictionary) -> (latitude: Double, longitude: Double)? {
    if let center = dictionary["center"] as? [Any],
       let latitude = doubleValue(center[safe: 0]),
       let longitude = doubleValue(center[safe: 1]),
       (-90...90).contains(latitude),
       (-180...180).contains(longitude) {
      return (latitude, longitude)
    }

    if let position = dictionary["position"] as? NSDictionary,
       let deg = position["deg"] as? [Any],
       let latitude = doubleValue(deg[safe: 0]),
       let longitude = doubleValue(deg[safe: 1]),
       (-90...90).contains(latitude),
       (-180...180).contains(longitude) {
      return (latitude, longitude)
    }

    let latitude = doubleValue(dictionary["lat"])
      ?? doubleValue(dictionary["latitude"])
      ?? doubleValue((dictionary["position"] as? NSDictionary)?["lat"])
      ?? doubleValue((dictionary["position"] as? NSDictionary)?["latitude"])
    let longitude = doubleValue(dictionary["lon"])
      ?? doubleValue(dictionary["lng"])
      ?? doubleValue(dictionary["longitude"])
      ?? doubleValue((dictionary["position"] as? NSDictionary)?["lon"])
      ?? doubleValue((dictionary["position"] as? NSDictionary)?["lng"])
      ?? doubleValue((dictionary["position"] as? NSDictionary)?["longitude"])

    guard let latitude, let longitude,
          (-90...90).contains(latitude),
          (-180...180).contains(longitude) else {
      return nil
    }
    return (latitude, longitude)
  }

  private static func label(from dictionary: NSDictionary) -> String? {
    if let advancedHours = dictionary["advancedHours"] as? NSNumber {
      return advancedHours.intValue == 0 ? "現在" : "+\(advancedHours.intValue)h"
    }
    if let advancedHours = dictionary["advancedHours"] as? Int {
      return advancedHours == 0 ? "現在" : "+\(advancedHours)h"
    }
    for key in ["validtime", "validTime", "time", "datetime", "targetDatetime"] {
      if let value = dictionary[key] as? NSDictionary,
         let jst = value["JST"] as? String, !jst.isEmpty {
        return shortLabel(from: jst)
      }
      if let value = dictionary[key] as? String, !value.isEmpty {
        return shortLabel(from: value)
      }
    }
    return nil
  }

  private static func shortLabel(from value: String) -> String {
    if let date = Date.jmaParse(value) {
      let formatter = DateFormatter()
      formatter.locale = Locale(identifier: "en_US_POSIX")
      formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
      formatter.dateFormat = "MM/dd HH'JST'"
      return formatter.string(from: date)
    }
    return value
  }

  private static func doubleValue(_ value: Any?) -> Double? {
    if let number = value as? NSNumber {
      return number.doubleValue
    }
    if let string = value as? String {
      return Double(string)
    }
    return nil
  }

  private static func intValue(_ value: Any?) -> Int? {
    if let number = value as? NSNumber {
      return number.intValue
    }
    if let string = value as? String {
      return Int(string)
    }
    return nil
  }

  private static func movementSpeed(from dictionary: NSDictionary?) -> String? {
    guard let dictionary else {
      return nil
    }
    if let note = dictionary["note"] as? NSDictionary,
       let jp = note["jp"] as? String {
      return jp
    }
    if let kmh = dictionary["km/h"] as? String {
      return "\(kmh)km/h"
    }
    return nil
  }

  private static func officialStatus(from category: String?) -> OfficialStatus {
    switch category?.uppercased() {
    case "TY", "STS":
      return .typhoon
    case "TS":
      return .tropicalStorm
    case "TD":
      return .tropicalDepression
    default:
      return .watch
    }
  }

  private static func riskTags(for status: OfficialStatus, windMS: Int?) -> [RiskTag] {
    var tags: [RiskTag] = [.marine]
    if [.typhoon, .tropicalStorm].contains(status) {
      tags.append(.strongWind)
    }
    if let windMS, windMS >= 25 {
      tags.append(.rapidChange)
    }
    return tags
  }

  private func displayName(from json: Any) -> String {
    if let array = json as? [NSDictionary],
       let title = array.first(where: { ($0["part"] as? String) == "title" }) {
      let nameJP = (title["name"] as? NSDictionary)?["jp"] as? String
      let nameEN = (title["name"] as? NSDictionary)?["en"] as? String
      let typhoonNumber = title["typhoonNumber"] as? String ?? event.typhoonNumber
      if let typhoonNumber, typhoonNumber.allSatisfy(\.isNumber) {
        let number = Int(typhoonNumber.suffix(2)) ?? 0
        if let nameJP {
          return "気象庁 台風\(number)号 \(nameJP)"
        }
        if let nameEN {
          return "気象庁 台風\(number)号 \(nameEN.capitalized)"
        }
        return "気象庁 台風\(number)号"
      }
      if let nameJP {
        return "気象庁 \(nameJP)"
      }
    }
    return event.headTitle ?? event.eventId ?? "気象庁 台風情報"
  }
}

private extension Date {
  static func jmaParse(_ value: String) -> Date? {
    let iso = ISO8601DateFormatter()
    iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    if let date = iso.date(from: value) {
      return date
    }
    iso.formatOptions = [.withInternetDateTime]
    if let date = iso.date(from: value) {
      return date
    }

    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ssXXXXX"
    return formatter.date(from: value)
  }
}

private extension Array {
  subscript(safe index: Int) -> Element? {
    indices.contains(index) ? self[index] : nil
  }
}
