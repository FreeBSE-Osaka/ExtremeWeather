import Foundation

struct HimawariImageSource {
  var fetchLatestImage: @Sendable (HimawariProduct) async throws -> HimawariImage

  static let live = HimawariImageSource(
    fetchLatestImage: { product in
      var components = URLComponents(
        url: URL(string: "https://www.jma.go.jp/bosai/himawari/data/satimg/targetTimes_fd.json")!,
        resolvingAgainstBaseURL: false
      )!
      components.queryItems = [
        URLQueryItem(
          name: "_",
          value: String(Int(Date().timeIntervalSince1970 / 60))
        )
      ]
      let request = URLRequest(
        url: components.url!,
        cachePolicy: .reloadIgnoringLocalCacheData,
        timeoutInterval: 15
      )
      var uncachedRequest = request
      uncachedRequest.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
      let (data, response) = try await URLSession.shared.data(for: uncachedRequest)
      if let httpResponse = response as? HTTPURLResponse,
         !(200...299).contains(httpResponse.statusCode) {
        throw HimawariImageSourceError.badStatus(httpResponse.statusCode)
      }

      let targets = try JSONDecoder().decode([HimawariTargetTime].self, from: data)
      guard let latest = targets.last else {
        throw HimawariImageSourceError.noTargetTime
      }

      let imageTime = String(latest.basetime.dropLast(2))
      guard let imageURL = URL(string: "https://www.jma.go.jp/bosai/himawari/data/Fd_disk/\(product.filePrefix)_\(imageTime).png") else {
        throw HimawariImageSourceError.badURL
      }

      return HimawariImage(
        product: product,
        imageURL: imageURL,
        basetime: latest.basetime,
        validtime: latest.validtime
      )
    }
  )
}

struct HimawariImage: Hashable {
  var product: HimawariProduct
  var imageURL: URL
  var basetime: String
  var validtime: String

  var displayTime: String {
    guard let date = Date.himawariParse(validtime) else {
      return validtime
    }
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
    formatter.dateFormat = "M/d HH:mm"
    return formatter.string(from: date)
  }
}

enum HimawariProduct: String, CaseIterable, Identifiable, Hashable {
  case infrared
  case visible
  case waterVapor
  case trueColor

  var id: String { rawValue }

  var title: String {
    switch self {
    case .infrared: "赤外"
    case .visible: "可視"
    case .waterVapor: "水蒸気"
    case .trueColor: "トゥルーカラー"
    }
  }

  var filePrefix: String {
    switch self {
    case .infrared: "sat_ir"
    case .visible: "sat_vs"
    case .waterVapor: "sat_wv"
    case .trueColor: "sat_rep"
    }
  }

  var note: String {
    switch self {
    case .infrared: "夜間も使える雲域確認の基本画像です。"
    case .visible: "昼間の雲の形や低い雲の判別に向きます。"
    case .waterVapor: "乾燥域、上層流、トラフの確認に向きます。"
    case .trueColor: "見た目に近い色で雲と地表を確認します。"
    }
  }
}

private struct HimawariTargetTime: Decodable {
  var basetime: String
  var validtime: String
}

private enum HimawariImageSourceError: LocalizedError {
  case badStatus(Int)
  case noTargetTime
  case badURL

  var errorDescription: String? {
    switch self {
    case .badStatus(let status):
      "ひまわり画像時刻の取得に失敗しました。HTTP \(status)"
    case .noTargetTime:
      "利用可能なひまわり画像時刻がありません。"
    case .badURL:
      "ひまわり画像URLを作成できませんでした。"
    }
  }
}

private extension Date {
  static func himawariParse(_ value: String) -> Date? {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMddHHmmss"
    return formatter.date(from: value)
  }
}
