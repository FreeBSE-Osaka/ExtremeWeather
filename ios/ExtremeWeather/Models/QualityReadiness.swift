import Foundation

enum SourceReviewState: String, Codable, Sendable {
  case reviewed = "アプリ内表示確認済み"
  case pending = "公開前の条件確認が必要"
}

struct DataSourceGovernanceEntry: Identifiable, Hashable, Sendable {
  var id: String
  var provider: String
  var product: String
  var accessMethod: String
  var updateCadence: String
  var attribution: String
  var usageTerms: String
  var commercialUse: String
  var redistribution: String
  var fallback: String
  var cachePolicy: String
  var termsURL: URL?
  var reviewState: SourceReviewState

  static let majorSources: [DataSourceGovernanceEntry] = [
    .init(
      id: "open-meteo", provider: "Open-Meteo", product: "地点予報・実況統合値",
      accessMethod: "HTTPS API", updateCadence: "取得ごとに最新値を確認",
      attribution: "Weather data by Open-Meteo.com（数値予報）",
      usageTerms: "利用条件URLをアプリ内から確認可能", commercialUse: "公開前に契約・用途を再確認",
      redistribution: "取得データそのものの再配布は行わない", fallback: "12時間以内の保存データを古いデータとして表示",
      cachePolicy: "予報キャッシュ12時間、鮮度3時間を目安", termsURL: URL(string: "https://open-meteo.com/en/terms"),
      reviewState: .reviewed
    ),
    .init(
      id: "jma", provider: "気象庁", product: "台風・警報・ひまわり",
      accessMethod: "公式Web・公開画像", updateCadence: "公式発表時刻に準拠",
      attribution: "出典: 気象庁", usageTerms: "気象庁ホームページ利用規約を公開前に再確認",
      commercialUse: "公開前に表示方法を含め再確認", redistribution: "加工・転載条件を個別確認",
      fallback: "最終取得時刻を示し、取得失敗中は安全判定しない", cachePolicy: "画面表示に必要な短期キャッシュのみ",
      termsURL: URL(string: "https://www.jma.go.jp/jma/kishou/info/coment.html"), reviewState: .pending
    ),
    .init(
      id: "jtwc", provider: "JTWC", product: "熱帯低気圧警報・進路",
      accessMethod: "公式Web・公開プロダクト", updateCadence: "警報更新時刻に準拠",
      attribution: "出典: JTWC", usageTerms: "米政府・提供サイトの条件を公開前に再確認",
      commercialUse: "公開前に確認", redistribution: "原文・画像の再配布条件を確認",
      fallback: "JMA公式情報を優先し、JTWC欠損を明示", cachePolicy: "最終成功データと発表時刻を保持",
      termsURL: URL(string: "https://www.metoc.navy.mil/jtwc/jtwc.html"), reviewState: .pending
    ),
    .init(
      id: "noaa-gfs", provider: "NOAA / NCEP", product: "GFS・GEFS",
      accessMethod: "NOMADS GRIB2", updateCadence: "モデルrunごと",
      attribution: "NOAA GFS / GEFS", usageTerms: "NOMADS利用条件と負荷制限を公開前に確認",
      commercialUse: "公開前に確認", redistribution: "派生表示と生データ配布を分けて確認",
      fallback: "保存済みrunを時刻付きで表示。破損時は再取得", cachePolicy: "run単位。利用者が削除可能",
      termsURL: URL(string: "https://nomads.ncep.noaa.gov/"), reviewState: .pending
    ),
    .init(
      id: "ecmwf", provider: "ECMWF", product: "IFS・AIFS・EPS Open Data",
      accessMethod: "公開データ・公開チャート", updateCadence: "配信runごと",
      attribution: "ECMWF Open Data", usageTerms: "Open Dataライセンスと各プロダクト条件を確認",
      commercialUse: "プロダクトごとに公開前確認", redistribution: "原データと派生物を分けて確認",
      fallback: "GFS等へ自動置換せず、未配信・欠損を明示", cachePolicy: "run単位。発表時刻を常時表示",
      termsURL: URL(string: "https://www.ecmwf.int/en/forecasts/datasets/open-data"), reviewState: .pending
    )
  ]
}

struct ForecastArchiveEntry: Identifiable, Codable, Equatable, Sendable {
  var id: UUID
  var generatedAt: Date
  var locationName: String
  var latitude: Double
  var longitude: Double
  var sourceName: String
  var datasetName: String
  var dataTime: Date?
  var validUntil: Date?
  var cacheState: WeatherCacheState
  var freshness: WeatherFreshness
  var missingState: WeatherMissingState
  var failureReason: String?
  var hazards: [ExtremeHazardEvent]
}

struct QualityRuntimeSnapshot: Sendable {
  var refreshedAt: Date
  var networkStatus: String
  var isLowPowerModeEnabled: Bool
  var thermalState: String
  var uptime: TimeInterval
  var cacheBytes: Int64
  var applicationSupportBytes: Int64
  var lastMemoryWarningAt: Date?
}

struct NotificationVerificationSummary: Sendable {
  var confirmed: Int
  var falseAlarms: Int
  var uncertain: Int
  var unrated: Int
}
