import Foundation

struct LocationHazardForecast: Equatable, Sendable, Codable {
  struct DailyValue: Equatable, Sendable, Identifiable, Codable {
    var id: Date { date }
    var date: Date
    var maximumTemperatureC: Double
    var minimumTemperatureC: Double
    var precipitationMM: Double
    var snowfallCM: Double
  }

  struct HourlyValue: Equatable, Sendable, Identifiable, Codable {
    var id: Date { date }
    var date: Date
    var temperatureC: Double?
    var apparentTemperatureC: Double?
    var precipitationMM: Double?
    var snowfallCM: Double?
    var windSpeedMS: Double?
    var windGustMS: Double?
    var weatherCode: Int?
  }

  var fetchedAt: Date
  var currentTemperatureC: Double?
  var currentPrecipitationMM: Double?
  var currentPressureHPa: Double?
  var currentWindSpeedMS: Double?
  var currentRelativeHumidityPercent: Double?
  var currentCloudCoverPercent: Double?
  var daily: [DailyValue]
  var hourly: [HourlyValue]

  var hottestDay: DailyValue? {
    daily.max(by: { $0.maximumTemperatureC < $1.maximumTemperatureC })
  }

  var snowiestDay: DailyValue? {
    daily.max(by: { $0.snowfallCM < $1.snowfallCM })
  }
}

enum LocationHazardForecastService {
  static func fetch(for location: MonitoringLocationSnapshot) async throws -> LocationHazardForecast {
    var components = URLComponents(string: "https://api.open-meteo.com/v1/forecast")
    components?.queryItems = [
      URLQueryItem(name: "latitude", value: String(location.latitude)),
      URLQueryItem(name: "longitude", value: String(location.longitude)),
      URLQueryItem(name: "current", value: "temperature_2m,relative_humidity_2m,precipitation,pressure_msl,wind_speed_10m,cloud_cover"),
      URLQueryItem(name: "hourly", value: "temperature_2m,apparent_temperature,precipitation,snowfall,wind_speed_10m,wind_gusts_10m,weather_code"),
      URLQueryItem(name: "daily", value: "temperature_2m_max,temperature_2m_min,precipitation_sum,snowfall_sum"),
      URLQueryItem(name: "forecast_days", value: "16"),
      URLQueryItem(name: "timezone", value: "auto"),
      URLQueryItem(name: "wind_speed_unit", value: "ms")
    ]
    guard let url = components?.url else {
      throw LocationHazardForecastError.invalidURL
    }
    var request = URLRequest(url: url)
    request.timeoutInterval = 20
    request.cachePolicy = .reloadRevalidatingCacheData
    request.setValue("ExtremeWeather-iOS/0.1", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: request)
    if let response = response as? HTTPURLResponse,
       !(200...299).contains(response.statusCode) {
      throw LocationHazardForecastError.badStatus(response.statusCode)
    }
    let payload = try JSONDecoder().decode(OpenMeteoForecastPayload.self, from: data)
    return try payload.forecast()
  }
}

private struct OpenMeteoForecastPayload: Decodable {
  struct Current: Decodable {
    var time: String?
    var temperature2m: Double?
    var precipitation: Double?
    var pressureMSL: Double?
    var windSpeed10m: Double?
    var relativeHumidity2m: Double?
    var cloudCover: Double?

    enum CodingKeys: String, CodingKey {
      case time
      case temperature2m = "temperature_2m"
      case precipitation
      case pressureMSL = "pressure_msl"
      case windSpeed10m = "wind_speed_10m"
      case relativeHumidity2m = "relative_humidity_2m"
      case cloudCover = "cloud_cover"
    }
  }

  struct Hourly: Decodable {
    var time: [String]
    var temperature: [Double?]
    var apparentTemperature: [Double?]
    var precipitation: [Double?]
    var snowfall: [Double?]
    var windSpeed: [Double?]
    var windGusts: [Double?]
    var weatherCode: [Int?]

    enum CodingKeys: String, CodingKey {
      case time
      case temperature = "temperature_2m"
      case apparentTemperature = "apparent_temperature"
      case precipitation
      case snowfall
      case windSpeed = "wind_speed_10m"
      case windGusts = "wind_gusts_10m"
      case weatherCode = "weather_code"
    }
  }

  struct Daily: Decodable {
    var time: [String]
    var maximumTemperature: [Double?]
    var minimumTemperature: [Double?]
    var precipitation: [Double?]
    var snowfall: [Double?]

    enum CodingKeys: String, CodingKey {
      case time
      case maximumTemperature = "temperature_2m_max"
      case minimumTemperature = "temperature_2m_min"
      case precipitation = "precipitation_sum"
      case snowfall = "snowfall_sum"
    }
  }

  var current: Current?
  var hourly: Hourly?
  var daily: Daily
  var utcOffsetSeconds: Int?

  enum CodingKeys: String, CodingKey {
    case current
    case hourly
    case daily
    case utcOffsetSeconds = "utc_offset_seconds"
  }

  func forecast() throws -> LocationHazardForecast {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.timeZone = TimeZone(secondsFromGMT: utcOffsetSeconds ?? 0)
    formatter.dateFormat = "yyyy-MM-dd"
    let count = [
      daily.time.count,
      daily.maximumTemperature.count,
      daily.minimumTemperature.count,
      daily.precipitation.count,
      daily.snowfall.count
    ].min() ?? 0
    let values = (0..<count).compactMap { index -> LocationHazardForecast.DailyValue? in
      guard let date = formatter.date(from: daily.time[index]),
            let maximum = daily.maximumTemperature[index],
            let minimum = daily.minimumTemperature[index] else {
        return nil
      }
      return LocationHazardForecast.DailyValue(
        date: date,
        maximumTemperatureC: maximum,
        minimumTemperatureC: minimum,
        precipitationMM: daily.precipitation[index] ?? 0,
        snowfallCM: daily.snowfall[index] ?? 0
      )
    }
    let hourlyFormatter = DateFormatter()
    hourlyFormatter.locale = Locale(identifier: "en_US_POSIX")
    hourlyFormatter.timeZone = formatter.timeZone
    hourlyFormatter.dateFormat = "yyyy-MM-dd'T'HH:mm"
    let hourlyValues: [LocationHazardForecast.HourlyValue]
    if let hourly {
      let hourlyCount = [
        hourly.time.count,
        hourly.temperature.count,
        hourly.apparentTemperature.count,
        hourly.precipitation.count,
        hourly.snowfall.count,
        hourly.windSpeed.count,
        hourly.windGusts.count,
        hourly.weatherCode.count
      ].min() ?? 0
      hourlyValues = (0..<hourlyCount).compactMap { index in
        guard let date = hourlyFormatter.date(from: hourly.time[index]) else {
          return nil
        }
        return LocationHazardForecast.HourlyValue(
          date: date,
          temperatureC: hourly.temperature[index],
          apparentTemperatureC: hourly.apparentTemperature[index],
          precipitationMM: hourly.precipitation[index],
          snowfallCM: hourly.snowfall[index],
          windSpeedMS: hourly.windSpeed[index],
          windGustMS: hourly.windGusts[index],
          weatherCode: hourly.weatherCode[index]
        )
      }
    } else {
      hourlyValues = []
    }

    return LocationHazardForecast(
      fetchedAt: Date(),
      currentTemperatureC: current?.temperature2m,
      currentPrecipitationMM: current?.precipitation,
      currentPressureHPa: current?.pressureMSL,
      currentWindSpeedMS: current?.windSpeed10m,
      currentRelativeHumidityPercent: current?.relativeHumidity2m,
      currentCloudCoverPercent: current?.cloudCover,
      daily: values,
      hourly: hourlyValues
    )
  }
}

private enum LocationHazardForecastError: LocalizedError {
  case invalidURL
  case badStatus(Int)
  case invalidDate

  var errorDescription: String? {
    switch self {
    case .invalidURL:
      "監視地点の予報URLを作成できませんでした。"
    case .badStatus(let status):
      "監視地点の予報を取得できませんでした。HTTP \(status)"
    case .invalidDate:
      "監視地点の予報日付を読み取れませんでした。"
    }
  }
}
