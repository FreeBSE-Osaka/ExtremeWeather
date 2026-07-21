import Foundation

actor JTWCDevelopmentHistoryStore {
  static let shared = JTWCDevelopmentHistoryStore()

  private struct Record: Codable {
    var investID: String
    var likelihood: JTWCDevelopmentLikelihood
    var latitude: Double
    var longitude: Double
    var issuedAt: Date
  }

  private let fileURL: URL
  private var records: [Record]

  init(fileManager: FileManager = .default) {
    let cacheDirectory = fileManager.urls(for: .cachesDirectory, in: .userDomainMask)[0]
      .appendingPathComponent("ExtremeWeather", isDirectory: true)
    try? fileManager.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    fileURL = cacheDirectory.appendingPathComponent("jtwc-development-history-v1.json")
    if let data = try? Data(contentsOf: fileURL),
       let decoded = try? JSONDecoder().decode([Record].self, from: data) {
      records = decoded
    } else {
      records = []
    }
  }

  func recordAndEnrich(_ outlooks: [JTWCDevelopmentOutlook]) -> [JTWCDevelopmentOutlook] {
    let cutoff = Date().addingTimeInterval(-7 * 24 * 60 * 60)
    records.removeAll { $0.issuedAt < cutoff }

    let enriched = outlooks.map { outlook -> JTWCDevelopmentOutlook in
      var result = outlook
      let candidates = records.filter {
        $0.investID.caseInsensitiveCompare(outlook.investID) == .orderedSame
          && $0.issuedAt < outlook.issuedAt.addingTimeInterval(-60 * 60)
      }
      if let previous = candidates
        .filter({ (18 * 60 * 60...30 * 60 * 60).contains(outlook.issuedAt.timeIntervalSince($0.issuedAt)) })
        .min(by: {
          abs(outlook.issuedAt.timeIntervalSince($0.issuedAt) - 24 * 60 * 60)
            < abs(outlook.issuedAt.timeIntervalSince($1.issuedAt) - 24 * 60 * 60)
        }) {
        result.change24Hours = JTWCDevelopmentChange(
          previousLikelihood: previous.likelihood,
          hours: outlook.issuedAt.timeIntervalSince(previous.issuedAt) / 3_600,
          distanceKM: Self.distanceKM(
            from: (previous.latitude, previous.longitude),
            to: (outlook.latitude, outlook.longitude)
          ),
          bearingDegrees: Self.bearingDegrees(
            from: (previous.latitude, previous.longitude),
            to: (outlook.latitude, outlook.longitude)
          )
        )
      }
      return result
    }

    for outlook in outlooks {
      let duplicate = records.contains {
        $0.investID.caseInsensitiveCompare(outlook.investID) == .orderedSame
          && abs($0.issuedAt.timeIntervalSince(outlook.issuedAt)) < 60
      }
      if !duplicate {
        records.append(
          Record(
            investID: outlook.investID,
            likelihood: outlook.likelihood,
            latitude: outlook.latitude,
            longitude: outlook.longitude,
            issuedAt: outlook.issuedAt
          )
        )
      }
    }
    records.sort { $0.issuedAt < $1.issuedAt }
    save()
    return enriched
  }

  private func save() {
    guard let data = try? JSONEncoder().encode(records) else { return }
    try? data.write(to: fileURL, options: .atomic)
  }

  private static func distanceKM(
    from: (latitude: Double, longitude: Double),
    to: (latitude: Double, longitude: Double)
  ) -> Double {
    let radius = 6_371.0
    let latitudeDelta = (to.latitude - from.latitude) * .pi / 180
    let longitudeDelta = (to.longitude - from.longitude) * .pi / 180
    let firstLatitude = from.latitude * .pi / 180
    let secondLatitude = to.latitude * .pi / 180
    let value = sin(latitudeDelta / 2) * sin(latitudeDelta / 2)
      + cos(firstLatitude) * cos(secondLatitude)
        * sin(longitudeDelta / 2) * sin(longitudeDelta / 2)
    return radius * 2 * atan2(sqrt(value), sqrt(max(1 - value, 0)))
  }

  private static func bearingDegrees(
    from: (latitude: Double, longitude: Double),
    to: (latitude: Double, longitude: Double)
  ) -> Double {
    let firstLatitude = from.latitude * .pi / 180
    let secondLatitude = to.latitude * .pi / 180
    let longitudeDelta = (to.longitude - from.longitude) * .pi / 180
    let y = sin(longitudeDelta) * cos(secondLatitude)
    let x = cos(firstLatitude) * sin(secondLatitude)
      - sin(firstLatitude) * cos(secondLatitude) * cos(longitudeDelta)
    return (atan2(y, x) * 180 / .pi + 360).truncatingRemainder(dividingBy: 360)
  }
}
