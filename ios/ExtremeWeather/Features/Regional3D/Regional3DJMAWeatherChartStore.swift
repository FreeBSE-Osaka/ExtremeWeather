import Foundation
import UIKit

struct Regional3DJMAWeatherChart {
  let image: UIImage
  let validTime: Date
  let fetchedAt: Date
  let filename: String
  let isCached: Bool
}

enum Regional3DJMAWeatherChartError: LocalizedError {
  case invalidList
  case noCurrentChart
  case invalidImage

  var errorDescription: String? {
    switch self {
    case .invalidList: "気象庁の天気図一覧を読み取れませんでした。"
    case .noCurrentChart: "気象庁の実況天気図が一覧にありません。"
    case .invalidImage: "気象庁の実況天気図画像を読み取れませんでした。"
    }
  }
}

enum Regional3DJMAWeatherChartStore {
  private static let listURL = URL(string: "https://www.jma.go.jp/bosai/weather_map/data/list.json")!
  private static let imageRoot = URL(string: "https://www.jma.go.jp/bosai/weather_map/data/png/")!

  static func fetchLatest() async throws -> Regional3DJMAWeatherChart {
    do {
      let (listData, response) = try await URLSession.shared.data(from: listURL)
      guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
        throw Regional3DJMAWeatherChartError.invalidList
      }
      let list = try JSONDecoder().decode(WeatherMapList.self, from: listData)
      guard let filename = list.near.now.max(by: {
        (validTime(from: $0) ?? .distantPast) < (validTime(from: $1) ?? .distantPast)
      }) else {
        throw Regional3DJMAWeatherChartError.noCurrentChart
      }
      let url = imageRoot.appendingPathComponent(filename)
      let (data, imageResponse) = try await URLSession.shared.data(from: url)
      guard let imageHTTP = imageResponse as? HTTPURLResponse,
            (200...299).contains(imageHTTP.statusCode),
            let image = UIImage(data: data) else {
        throw Regional3DJMAWeatherChartError.invalidImage
      }
      let chartValidTime = validTime(from: filename) ?? Date()
      try save(data: data, filename: filename)
      return Regional3DJMAWeatherChart(
        image: image,
        validTime: chartValidTime,
        fetchedAt: Date(),
        filename: filename,
        isCached: false
      )
    } catch {
      if let cached = cachedChart() { return cached }
      throw error
    }
  }

  static func cachedChart() -> Regional3DJMAWeatherChart? {
    let files = (try? FileManager.default.contentsOfDirectory(
      at: cacheDirectory,
      includingPropertiesForKeys: [.contentModificationDateKey],
      options: [.skipsHiddenFiles]
    )) ?? []
    guard let url = files
      .filter({ $0.pathExtension.lowercased() == "png" })
      .max(by: { $0.lastPathComponent < $1.lastPathComponent }),
      let data = try? Data(contentsOf: url),
      let image = UIImage(data: data) else { return nil }
    let modification = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()
    return Regional3DJMAWeatherChart(
      image: image,
      validTime: validTime(from: url.lastPathComponent) ?? modification,
      fetchedAt: modification,
      filename: url.lastPathComponent,
      isCached: true
    )
  }

  private static func save(data: Data, filename: String) throws {
    try FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    let destination = cacheDirectory.appendingPathComponent(filename)
    try data.write(to: destination, options: .atomic)
    let oldFiles = ((try? FileManager.default.contentsOfDirectory(
      at: cacheDirectory,
      includingPropertiesForKeys: nil
    )) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
    for old in oldFiles.dropFirst(4) { try? FileManager.default.removeItem(at: old) }
  }

  private static var cacheDirectory: URL {
    let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first!
    return root.appendingPathComponent("Regional3DJMAWeatherCharts", isDirectory: true)
  }

  private static func validTime(from filename: String) -> Date? {
    guard let range = filename.range(
      of: #"_20\d{12}_MET_CHT"#,
      options: .regularExpression
    ) else { return nil }
    let timestamp = filename[range].dropFirst().prefix(14)
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.calendar = Calendar(identifier: .gregorian)
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMddHHmmss"
    return formatter.date(from: String(timestamp))
  }
}

private struct WeatherMapList: Decodable {
  struct ChartArea: Decodable {
    let now: [String]
  }

  let near: ChartArea
}
