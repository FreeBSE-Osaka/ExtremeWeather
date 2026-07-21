import Foundation
import Security

enum OpenAIAPIKeyStore {
  private static let service = "com.freebse.ExtremeWeather.openai"
  private static let account = "personal-api-key"

  static func load() -> String? {
#if DEBUG
    if let debugKey = ProcessInfo.processInfo.environment["EXTREMEWEATHER_OPENAI_API_KEY"]?
      .trimmingCharacters(in: .whitespacesAndNewlines),
       !debugKey.isEmpty {
      return debugKey
    }
#endif
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account,
      kSecReturnData as String: true,
      kSecMatchLimit as String: kSecMatchLimitOne
    ]
    var result: CFTypeRef?
    guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
          let data = result as? Data,
          let key = String(data: data, encoding: .utf8) else {
      return nil
    }
    return key
  }

  static func save(_ key: String) throws {
    let normalized = key.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !normalized.isEmpty else { throw OpenAIWeatherAnalysisError.missingAPIKey }
    let baseQuery: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account
    ]
    SecItemDelete(baseQuery as CFDictionary)
    var insert = baseQuery
    insert[kSecValueData as String] = Data(normalized.utf8)
    insert[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
    let status = SecItemAdd(insert as CFDictionary, nil)
    guard status == errSecSuccess else {
      throw OpenAIWeatherAnalysisError.keychain(status)
    }
  }

  static func delete() {
    let query: [String: Any] = [
      kSecClass as String: kSecClassGenericPassword,
      kSecAttrService as String: service,
      kSecAttrAccount as String: account
    ]
    SecItemDelete(query as CFDictionary)
  }
}

enum OpenAIWeatherModel: String, CaseIterable, Identifiable {
  case efficient = "gpt-5.4-mini"
  case detailed = "gpt-5.5"

  var id: String { rawValue }
  var title: String {
    switch self {
    case .efficient: "標準（高速）"
    case .detailed: "詳細"
    }
  }
}

struct OpenAIWeatherAnalysisResult: Sendable {
  var text: String
  var responseID: String
  var model: String
}

enum OpenAIWeatherAnalysisService {
  static func analyze(
    location: MonitoringLocationSnapshot,
    forecast: LocationHazardForecast,
    observations: [SelfObservationSample],
    model: OpenAIWeatherModel
  ) async throws -> OpenAIWeatherAnalysisResult {
    guard let key = OpenAIAPIKeyStore.load(), !key.isEmpty else {
      throw OpenAIWeatherAnalysisError.missingAPIKey
    }

    var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 60
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(
      ResponsesRequest(
        model: model.rawValue,
        instructions: instructions,
        input: input(location: location, forecast: forecast, observations: observations),
        maxOutputTokens: 1_400
      )
    )

    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw OpenAIWeatherAnalysisError.invalidResponse
    }
    guard (200...299).contains(http.statusCode) else {
      let message = (try? JSONDecoder().decode(OpenAIErrorEnvelope.self, from: data))?.error.message
      throw OpenAIWeatherAnalysisError.http(http.statusCode, message)
    }
    let payload = try JSONDecoder().decode(ResponsesPayload.self, from: data)
    let text = payload.output
      .flatMap(\.content)
      .filter { $0.type == "output_text" }
      .compactMap(\.text)
      .joined(separator: "\n")
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw OpenAIWeatherAnalysisError.emptyOutput }
    return OpenAIWeatherAnalysisResult(text: text, responseID: payload.id, model: payload.model)
  }

  static func testConnection(model: OpenAIWeatherModel) async throws -> String {
    guard let key = OpenAIAPIKeyStore.load(), !key.isEmpty else {
      throw OpenAIWeatherAnalysisError.missingAPIKey
    }
    var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 30
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(
      ResponsesRequest(
        model: model.rawValue,
        instructions: "接続確認です。余計な説明は不要です。",
        input: "日本語で『接続できました』とのみ答えてください。",
        maxOutputTokens: 40
      )
    )
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw OpenAIWeatherAnalysisError.invalidResponse
    }
    guard (200...299).contains(http.statusCode) else {
      let message = (try? JSONDecoder().decode(OpenAIErrorEnvelope.self, from: data))?.error.message
      throw OpenAIWeatherAnalysisError.http(http.statusCode, message)
    }
    let payload = try JSONDecoder().decode(ResponsesPayload.self, from: data)
    return payload.output.flatMap(\.content).compactMap(\.text).joined(separator: "\n")
  }

  private static let instructions = """
  あなたはExtremeWeatherの極端気象観測支援アナリストです。一般的な今日の天気案内ではなく、猛暑、短時間強雨、雷雨、強風、気圧急変、降雪・大雪など現在地の急変リスクを日本語で分析してください。
  与えられた数値だけを根拠にし、データにない警報やレーダー所見を作らないでください。最初に重要度を「低・中・高」で示し、根拠、反証または不確実性、次に確認すべき公式情報を簡潔に分けてください。これは参考分析であり、気象庁の警報・注意報を置き換えないと明記してください。
  """

  private static func input(
    location: MonitoringLocationSnapshot,
    forecast: LocationHazardForecast,
    observations: [SelfObservationSample]
  ) -> String {
    let daily = forecast.daily.prefix(16).map {
      String(format: "%@: 最高%.1f℃ 最低%.1f℃ 降水%.1fmm 降雪%.1fcm",
             $0.date.formatted(date: .numeric, time: .omitted),
             $0.maximumTemperatureC, $0.minimumTemperatureC,
             $0.precipitationMM, $0.snowfallCM)
    }.joined(separator: "\n")
    let recent = observations.suffix(12).map(\.analysisLine).joined(separator: "\n")
    return """
    監視地点: \(location.name) (\(location.coordinateText))
    取得時刻: \(forecast.fetchedAt.formatted(date: .numeric, time: .standard))
    現在気温: \(format(forecast.currentTemperatureC, unit: "℃"))
    現在降水: \(format(forecast.currentPrecipitationMM, unit: "mm"))
    海面更正気圧: \(format(forecast.currentPressureHPa, unit: "hPa"))
    10m風速: \(format(forecast.currentWindSpeedMS, unit: "m/s"))
    相対湿度: \(format(forecast.currentRelativeHumidityPercent, unit: "%"))
    雲量: \(format(forecast.currentCloudCoverPercent, unit: "%"))

    16日予報:
    \(daily)

    端末セルフ観測（新しい順ではなく時系列、空なら未観測）:
    \(recent.isEmpty ? "未観測" : recent)
    """
  }

  private static func format(_ value: Double?, unit: String) -> String {
    guard let value else { return "未取得" }
    return String(format: "%.1f%@", value, unit)
  }
}

enum OpenAITextToSpeechService {
  static func synthesize(_ text: String) async throws -> Data {
    guard let key = OpenAIAPIKeyStore.load(), !key.isEmpty else {
      throw OpenAIWeatherAnalysisError.missingAPIKey
    }
    var request = URLRequest(url: URL(string: "https://api.openai.com/v1/audio/speech")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 90
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(
      SpeechRequest(
        model: "gpt-4o-mini-tts",
        voice: "marin",
        input: String(text.prefix(4_000)),
        instructions: "落ち着いた日本のテレビ気象解説者として、数値と固有名詞を明瞭に読み上げてください。煽らず、専門的で聞き取りやすい口調にしてください。",
        responseFormat: "mp3",
        speed: 1.0
      )
    )
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw OpenAIWeatherAnalysisError.invalidResponse
    }
    guard (200...299).contains(http.statusCode) else {
      let message = (try? JSONDecoder().decode(OpenAIErrorEnvelope.self, from: data))?.error.message
      throw OpenAIWeatherAnalysisError.http(http.statusCode, message)
    }
    guard !data.isEmpty else { throw OpenAIWeatherAnalysisError.emptyOutput }
    return data
  }
}

struct OpenAICIMSSImageAnalysisResult: Sendable {
  var text: String
  var responseID: String
  var model: String
}

struct OpenAIBriefingImageResult: Sendable {
  var imageData: Data
  var model: String
}

enum OpenAIBriefingImageService {
  static func generate(
    briefing: ProfessionalForecastBriefing,
    slideTitle: String,
    slideBody: String,
    slideEyebrow: String
  ) async throws -> OpenAIBriefingImageResult {
    guard let key = OpenAIAPIKeyStore.load(), !key.isEmpty else {
      throw OpenAIWeatherAnalysisError.missingAPIKey
    }

    let facts = briefing.facts.filter(\.isAvailable).prefix(6)
      .map { "\($0.label): \($0.value)（\($0.sourceName)）" }
      .joined(separator: "\n")
    let prompt = """
    日本のテレビ気象番組の1枚の解説スライド用に、落ち着いた高品質の正方形インフォグラフィックを作成してください。
    対象地点は「\(briefing.locationName)」、基準時刻は「\(briefing.generatedAt.formatted(date: .long, time: .shortened))」です。
    青、濃紺、シアンを基調に、このページの話題に必要な気圧配置、雲、雨、風の視覚要素だけを使ってください。
    地図や台風の予想進路を事実のように創作せず、警報、台風発生、中心位置、雨量を追加しないでください。
    画像内の文字は大きな見出しと「AI生成イメージ・公式情報を確認」だけにし、小さな文字を詰め込まないでください。

    このページ:
    種別: \(slideEyebrow)
    見出し: \(slideTitle)
    解説: \(slideBody)

    参照を許す確定済み数値:
    \(facts)
    """

    var request = URLRequest(url: URL(string: "https://api.openai.com/v1/images/generations")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 180
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(
      ImageGenerationRequest(
        model: "gpt-image-2",
        prompt: String(prompt.prefix(12_000)),
        size: "1024x1024",
        quality: "low",
        n: 1
      )
    )

    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw OpenAIWeatherAnalysisError.invalidResponse
    }
    guard (200...299).contains(http.statusCode) else {
      let message = (try? JSONDecoder().decode(OpenAIErrorEnvelope.self, from: data))?.error.message
      throw OpenAIWeatherAnalysisError.http(http.statusCode, message)
    }
    let payload = try JSONDecoder().decode(ImageGenerationPayload.self, from: data)
    guard
      let encoded = payload.data.first?.b64JSON,
      let imageData = Data(base64Encoded: encoded),
      !imageData.isEmpty
    else {
      throw OpenAIWeatherAnalysisError.invalidImage
    }
    return OpenAIBriefingImageResult(imageData: imageData, model: "gpt-image-2")
  }
}

enum OpenAICIMSSImageAnalysisService {
  static func analyze(imageURL: URL) async throws -> OpenAICIMSSImageAnalysisResult {
    guard let key = OpenAIAPIKeyStore.load(), !key.isEmpty else {
      throw OpenAIWeatherAnalysisError.missingAPIKey
    }
    let (imageData, imageResponse) = try await URLSession.shared.data(from: imageURL)
    guard !imageData.isEmpty, imageData.count <= 12_000_000 else {
      throw OpenAIWeatherAnalysisError.invalidImage
    }
    let mimeType = (imageResponse as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type")?
      .split(separator: ";").first.map(String.init) ?? "image/jpeg"
    let dataURL = "data:\(mimeType);base64,\(imageData.base64EncodedString())"

    var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 120
    request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONEncoder().encode(
      VisionResponsesRequest(
        model: OpenAIWeatherModel.efficient.rawValue,
        instructions: """
        あなたは衛星気象画像の読影補助者です。CIMSS/SSEC画像に実際に見える内容だけを日本語で整理してください。
        観測できる特徴、気象学的な推定、不確実性、次に照合すべき公式資料を分けてください。
        画像だけから台風の発生、中心位置、最大風速、急発達を断定しないでください。日時、凡例、領域が読めない場合は明記してください。
        """,
        input: [
          VisionInputMessage(
            role: "user",
            content: [
              .text("このCIMSS画像を、雲域・乾燥域・上層流・対流の組織化・シアーの手掛かりという観点で短く解析してください。"),
              .image(dataURL)
            ]
          )
        ],
        maxOutputTokens: 900
      )
    )
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw OpenAIWeatherAnalysisError.invalidResponse
    }
    guard (200...299).contains(http.statusCode) else {
      let message = (try? JSONDecoder().decode(OpenAIErrorEnvelope.self, from: data))?.error.message
      throw OpenAIWeatherAnalysisError.http(http.statusCode, message)
    }
    let payload = try JSONDecoder().decode(ResponsesPayload.self, from: data)
    let text = payload.output.flatMap(\.content).compactMap(\.text)
      .joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw OpenAIWeatherAnalysisError.emptyOutput }
    return OpenAICIMSSImageAnalysisResult(text: text, responseID: payload.id, model: payload.model)
  }
}

private struct ResponsesRequest: Encodable {
  var model: String
  var instructions: String
  var input: String
  var maxOutputTokens: Int

  enum CodingKeys: String, CodingKey {
    case model, instructions, input
    case maxOutputTokens = "max_output_tokens"
  }
}

private struct SpeechRequest: Encodable {
  var model: String
  var voice: String
  var input: String
  var instructions: String
  var responseFormat: String
  var speed: Double

  enum CodingKeys: String, CodingKey {
    case model, voice, input, instructions, speed
    case responseFormat = "response_format"
  }
}

private struct VisionResponsesRequest: Encodable {
  var model: String
  var instructions: String
  var input: [VisionInputMessage]
  var maxOutputTokens: Int

  enum CodingKeys: String, CodingKey {
    case model, instructions, input
    case maxOutputTokens = "max_output_tokens"
  }
}

private struct ImageGenerationRequest: Encodable {
  var model: String
  var prompt: String
  var size: String
  var quality: String
  var n: Int
}

private struct ImageGenerationPayload: Decodable {
  struct Item: Decodable {
    var b64JSON: String

    enum CodingKeys: String, CodingKey {
      case b64JSON = "b64_json"
    }
  }
  var data: [Item]
}

private struct VisionInputMessage: Encodable {
  enum Content: Encodable {
    case text(String)
    case image(String)

    func encode(to encoder: Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      switch self {
      case .text(let text):
        try container.encode("input_text", forKey: .type)
        try container.encode(text, forKey: .text)
      case .image(let imageURL):
        try container.encode("input_image", forKey: .type)
        try container.encode(imageURL, forKey: .imageURL)
        try container.encode("high", forKey: .detail)
      }
    }

    enum CodingKeys: String, CodingKey {
      case type, text, detail
      case imageURL = "image_url"
    }
  }

  var role: String
  var content: [Content]
}

private struct ResponsesPayload: Decodable {
  struct OutputItem: Decodable {
    struct ContentItem: Decodable {
      var type: String
      var text: String?
    }
    var content: [ContentItem]
  }
  var id: String
  var model: String
  var output: [OutputItem]
}

private struct OpenAIErrorEnvelope: Decodable {
  struct APIError: Decodable { var message: String }
  var error: APIError
}

enum OpenAIWeatherAnalysisError: LocalizedError {
  case missingAPIKey
  case keychain(OSStatus)
  case invalidResponse
  case http(Int, String?)
  case emptyOutput
  case invalidImage

  var errorDescription: String? {
    switch self {
    case .missingAPIKey:
      "OpenAI APIキーを設定してください。"
    case .keychain(let status):
      "APIキーをKeychainへ保存できませんでした（\(status)）。"
    case .invalidResponse:
      "OpenAI APIの応答を確認できませんでした。"
    case .http(let status, let message):
      "OpenAI API HTTP \(status)\(message.map { ": \($0)" } ?? "")"
    case .emptyOutput:
      "AI分析の本文が空でした。"
    case .invalidImage:
      "解析対象画像を取得できないか、画像サイズが大きすぎます。"
    }
  }
}
