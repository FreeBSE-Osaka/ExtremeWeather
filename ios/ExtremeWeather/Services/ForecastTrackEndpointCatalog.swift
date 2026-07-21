import Foundation

struct ForecastTrackEndpoint: Decodable, Hashable, Identifiable {
  var id: String
  var title: String
  var url: URL
  var enabled: Bool
}

enum ForecastTrackEndpointCatalog {
  static let overrideKeys: [(key: String, id: String, title: String)] = [
    ("forecastTrackBundleURL", "manual", "手動進路バンドル"),
    ("forecastTrackBundleURL.gfs", "gfs", "GFS上書き"),
    ("forecastTrackBundleURL.ecmwfIFS", "ecmwf-ifs", "ECMWF IFS上書き"),
    ("forecastTrackBundleURL.aigfs", "aigfs", "AIGFS上書き"),
    ("forecastTrackBundleURL.ecmwfAIFS", "ecmwf-aifs", "ECMWF-AIFS上書き"),
    ("forecastTrackBundleURL.icon", "icon", "ICON上書き"),
    ("forecastTrackBundleURL.gefs", "gefs", "GEFS/HGEFS上書き"),
    ("forecastTrackBundleURL.hgefs", "gefs", "HGEFS上書き"),
    ("forecastTrackBundleURL.gsm", "gsm", "JMA GSM/MSM上書き")
  ]

  static var automaticEndpoints: [ForecastTrackEndpoint] {
    guard let url = Bundle.main.url(forResource: "ForecastTrackAutoEndpoints", withExtension: "json") else {
      return []
    }

    do {
      let data = try Data(contentsOf: url)
      return try JSONDecoder().decode([ForecastTrackEndpoint].self, from: data)
        .filter { $0.enabled && $0.url.scheme == "https" }
    } catch {
      return []
    }
  }

  static var overrideURLs: [URL] {
    overrideEndpoints.map(\.url)
  }

  static var overrideEndpoints: [ForecastTrackEndpoint] {
    overrideKeys.compactMap { item in
      guard let value = UserDefaults.standard.string(forKey: item.key)?.trimmingCharacters(in: .whitespacesAndNewlines),
            !value.isEmpty,
            let url = URL(string: value),
            url.scheme == "https" else {
        return nil
      }
      return ForecastTrackEndpoint(id: item.id, title: item.title, url: url, enabled: true)
    }
  }

  static var bundleURLs: [URL] {
    var seen = Set<URL>()
    return (automaticEndpoints.map(\.url) + overrideURLs).filter { url in
      seen.insert(url).inserted
    }
  }

  static func endpoints(forPresetID presetID: String) -> [ForecastTrackEndpoint] {
    let all = automaticEndpoints + overrideEndpoints
    if presetID == "manual" {
      return all
    }
    let ids = endpointIDs(forPresetID: presetID)
    return all.filter { endpoint in
      endpoint.id == "manual" || ids.contains(endpoint.id)
    }
  }

  private static func endpointIDs(forPresetID presetID: String) -> Set<String> {
    switch presetID {
    case "ecmwf-ifs":
      return ["ecmwf-ifs", "ecmwf", "ifs"]
    case "ecmwf-aifs":
      return ["ecmwf-aifs", "aifs"]
    case "aigfs":
      return ["aigfs", "ai-gfs"]
    case "gefs":
      return ["gefs", "hgefs"]
    case "gsm":
      return ["gsm", "jma-gsm", "msm", "jma-msm"]
    default:
      return [presetID]
    }
  }
}
