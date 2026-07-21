import Foundation
import MapKit
import SwiftUI

struct ForecastTrack: Identifiable, Hashable, Codable {
  var id: String
  var name: String
  var family: TrackFamily
  var source: String
  var runLabel: String?
  var updatedAt: Date?
  var points: [ForecastTrackPoint]

  var color: Color {
    switch family {
    case .official: .black
    case .gfs: .red
    case .ecmwf: .blue
    case .jma: .purple
    case .other: .gray
    }
  }

  var modelDisplayName: String {
    let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
    if !normalizedName.isEmpty {
      return normalizedName
    }
    return family.title
  }

  var modelShortCode: String {
    let haystack = "\(id) \(name) \(source)".lowercased()
    if isDirectOfficialTrack {
      if haystack.contains("jma") {
        return "JMA"
      }
      if haystack.contains("jtwc") {
        return "JTWC"
      }
      return "OFF"
    }
    if haystack.contains("aifs") {
      return "AIFS"
    }
    if haystack.contains("ecmwf") || haystack.contains("ifs") {
      return "IFS"
    }
    if haystack.contains("gefs") || haystack.contains("hgefs") {
      return "GEFS"
    }
    if haystack.contains("aigfs") || haystack.contains("ai-gfs") {
      return "AIGFS"
    }
    if haystack.contains("gfs") || haystack.contains("avno") {
      return "GFS"
    }
    if haystack.contains("gsm") || haystack.contains("msm") {
      return "GSM"
    }
    if haystack.contains("icon") || haystack.contains("dwd") {
      return "ICON"
    }
    return family.title
  }

  var guidanceRoleText: String {
    isDirectOfficialTrack ? "公式進路" : "補助モデル"
  }

  var lineStyle: StrokeStyle {
    if isDirectOfficialTrack {
      return StrokeStyle(lineWidth: 6, lineCap: .round, lineJoin: .round)
    }
    return StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round, dash: [8, 5])
  }

  var coordinates: [CLLocationCoordinate2D] {
    points.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
  }

  var labelCoordinate: CLLocationCoordinate2D? {
    guard !points.isEmpty else {
      return nil
    }
    let index = min(max(points.count / 2, 0), points.count - 1)
    let point = points[index]
    return CLLocationCoordinate2D(latitude: point.latitude, longitude: point.longitude)
  }

  static let previewTracks: [ForecastTrack] = [
    ForecastTrack(
      id: "jtwc-official-preview",
      name: "JTWC公式",
      family: .official,
      source: "内蔵サンプル",
      runLabel: "サンプル",
      updatedAt: nil,
      points: [
        ForecastTrackPoint(label: "現在", latitude: 18.9, longitude: 125.2),
        ForecastTrackPoint(label: "+24h", latitude: 21.0, longitude: 125.0),
        ForecastTrackPoint(label: "+48h", latitude: 24.0, longitude: 126.4),
        ForecastTrackPoint(label: "+72h", latitude: 28.0, longitude: 130.0),
        ForecastTrackPoint(label: "+96h", latitude: 33.0, longitude: 138.0)
      ]
    ),
    ForecastTrack(
      id: "gfs-preview",
      name: "GFS",
      family: .gfs,
      source: "内蔵サンプル",
      runLabel: "サンプル",
      updatedAt: nil,
      points: [
        ForecastTrackPoint(label: "現在", latitude: 18.8, longitude: 125.1),
        ForecastTrackPoint(label: "+24h", latitude: 20.5, longitude: 124.6),
        ForecastTrackPoint(label: "+48h", latitude: 23.0, longitude: 126.0),
        ForecastTrackPoint(label: "+72h", latitude: 29.0, longitude: 133.0),
        ForecastTrackPoint(label: "+96h", latitude: 35.0, longitude: 145.0)
      ]
    ),
    ForecastTrack(
      id: "ecmwf-preview",
      name: "ECMWF IFS",
      family: .ecmwf,
      source: "内蔵サンプル",
      runLabel: "サンプル",
      updatedAt: nil,
      points: [
        ForecastTrackPoint(label: "現在", latitude: 18.9, longitude: 125.0),
        ForecastTrackPoint(label: "+24h", latitude: 20.8, longitude: 125.4),
        ForecastTrackPoint(label: "+48h", latitude: 23.6, longitude: 128.0),
        ForecastTrackPoint(label: "+72h", latitude: 27.5, longitude: 134.0),
        ForecastTrackPoint(label: "+96h", latitude: 31.0, longitude: 142.0)
      ]
    ),
    ForecastTrack(
      id: "jma-preview",
      name: "JMA GSM",
      family: .jma,
      source: "内蔵サンプル",
      runLabel: "サンプル",
      updatedAt: nil,
      points: [
        ForecastTrackPoint(label: "現在", latitude: 18.9, longitude: 125.2),
        ForecastTrackPoint(label: "+24h", latitude: 20.4, longitude: 124.9),
        ForecastTrackPoint(label: "+48h", latitude: 22.8, longitude: 126.2),
        ForecastTrackPoint(label: "+72h", latitude: 26.0, longitude: 130.5)
      ]
    )
  ]
}

struct ForecastTrackBundle: Hashable, Codable {
  var stormId: String
  var generatedAt: Date?
  var tracks: [ForecastTrack]
}

struct ForecastTrackPoint: Identifiable, Hashable, Codable {
  var id = UUID()
  var label: String
  var latitude: Double
  var longitude: Double

  enum CodingKeys: String, CodingKey {
    case label
    case latitude
    case longitude
  }
}

enum TrackFamily: String, Hashable, Codable, CaseIterable {
  case official
  case gfs
  case ecmwf
  case jma
  case other

  var title: String {
    switch self {
    case .official: "公式"
    case .gfs: "GFS / GEFS"
    case .ecmwf: "ECMWF / AIFS"
    case .jma: "JMA"
    case .other: "その他"
    }
  }
}

extension ForecastTrack {
  var isDirectOfficialTrack: Bool {
    let normalizedID = id.lowercased()
    let normalizedSource = source.lowercased()
    return family == .official
      || normalizedID.hasPrefix("jtwc-")
      || normalizedID.hasPrefix("jma-")
      || normalizedSource.contains("jtwc")
      || normalizedSource.contains("jma official")
  }

  func isFresh(relativeTo now: Date = Date(), maxAge: TimeInterval = 72 * 3600) -> Bool {
    guard let updatedAt else {
      return false
    }
    return abs(updatedAt.timeIntervalSince(now)) <= maxAge
  }

  func matches(preset: ModelGuidancePreset) -> Bool {
    let haystack = "\(id) \(name) \(source)".lowercased()
    switch preset.id {
    case "jtwc":
      return id.lowercased().hasPrefix("jtwc-") || source.lowercased().contains("jtwc")
    case "jma":
      return id.lowercased().contains("jma") || source.lowercased().contains("jma")
    case "ecmwf-ifs":
      return !haystack.contains("aifs")
        && (haystack.contains("ecmwf ifs")
          || haystack.contains("ecmwf_ifs")
          || haystack.contains("ifs open data")
          || haystack.contains("ifs"))
    case "ecmwf-aifs":
      return haystack.contains("aifs")
    case "gfs":
      return (haystack.contains("gfs") || haystack.contains("avno"))
        && !haystack.contains("gefs")
        && !haystack.contains("hgefs")
        && !haystack.contains("aigfs")
    case "gefs":
      return haystack.contains("gefs") || haystack.contains("hgefs")
    case "aigfs":
      return haystack.contains("aigfs") || haystack.contains("ai-gfs")
    case "icon":
      return haystack.contains("icon") || haystack.contains("dwd")
    case "gsm":
      return haystack.contains("gsm") || haystack.contains("msm") || haystack.contains("jma_gsm")
    default:
      return haystack.contains(preset.id.lowercased()) || haystack.contains(preset.title.lowercased())
    }
  }

  var stormSelectionID: String {
    if id.lowercased().hasPrefix("jtwc-") {
      return id.lowercased()
    }
    for token in (id + " " + name).split(separator: " ") {
      let upper = token.uppercased()
      if upper.count == 3, upper.hasSuffix("W"), upper.prefix(2).allSatisfy(\.isNumber) {
        return "jtwc-\(upper.lowercased())"
      }
    }
    return id.lowercased()
  }

  func matches(stormID: String) -> Bool {
    guard !stormID.isEmpty else {
      return false
    }
    let normalized = stormID
      .lowercased()
      .replacingOccurrences(of: "jtwc-", with: "")
    return id.lowercased().contains(normalized) || name.lowercased().contains(normalized)
  }
}
