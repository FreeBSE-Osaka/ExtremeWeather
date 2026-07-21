import Foundation

struct NOMADSGFSWindRequest: Hashable {
  var runDate: Date
  var cycleHourUTC: Int
  var forecastHour: Int
  var bounds: Bounds

  struct Bounds: Hashable {
    var leftLongitude: Double
    var rightLongitude: Double
    var topLatitude: Double
    var bottomLatitude: Double
  }

  static let westernNorthPacificBounds = Bounds(
    leftLongitude: 100,
    rightLongitude: 170,
    topLatitude: 55,
    bottomLatitude: 0
  )

  static func latestLikelyRun(now: Date = Date(), bounds: Bounds = westernNorthPacificBounds) -> NOMADSGFSWindRequest {
    let utc = TimeZone(secondsFromGMT: 0)!
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = utc
    var components = calendar.dateComponents(in: utc, from: now)
    let hour = components.hour ?? 0
    let availableCycle = max(0, ((hour - 5) / 6) * 6)
    if hour < 5 {
      components.day = (components.day ?? 1) - 1
      components.hour = 18
    } else {
      components.hour = availableCycle
    }
    components.minute = 0
    components.second = 0
    let runDate = calendar.date(from: components) ?? now
    return NOMADSGFSWindRequest(runDate: runDate, cycleHourUTC: components.hour ?? 0, forecastHour: 0, bounds: bounds)
  }

  func url() -> URL? {
    var components = URLComponents(string: "https://nomads.ncep.noaa.gov/cgi-bin/filter_gfs_0p25.pl")
    components?.queryItems = [
      URLQueryItem(name: "dir", value: directoryPath),
      URLQueryItem(name: "file", value: fileName),
      URLQueryItem(name: "lev_10_m_above_ground", value: "on"),
      URLQueryItem(name: "var_UGRD", value: "on"),
      URLQueryItem(name: "var_VGRD", value: "on"),
      URLQueryItem(name: "subregion", value: ""),
      URLQueryItem(name: "leftlon", value: Self.format(bounds.leftLongitude)),
      URLQueryItem(name: "rightlon", value: Self.format(bounds.rightLongitude)),
      URLQueryItem(name: "toplat", value: Self.format(bounds.topLatitude)),
      URLQueryItem(name: "bottomlat", value: Self.format(bounds.bottomLatitude))
    ]
    return components?.url
  }

  var directoryPath: String {
    "/gfs.\(dateString)/\(cycleString)/atmos"
  }

  var fileName: String {
    "gfs.t\(cycleString)z.pgrb2.0p25.f\(String(format: "%03d", forecastHour))"
  }

  var cacheKey: String {
    "gfs_\(dateString)_\(cycleString)_f\(String(format: "%03d", forecastHour))_wind10m"
  }

  private var dateString: String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: 0)
    formatter.dateFormat = "yyyyMMdd"
    return formatter.string(from: runDate)
  }

  private var cycleString: String {
    String(format: "%02d", cycleHourUTC)
  }

  private static func format(_ value: Double) -> String {
    if value.rounded() == value {
      return String(Int(value))
    }
    return String(format: "%.2f", value)
  }
}
