import Foundation

struct WeatherDataSource: Identifiable, Hashable, Codable {
  var id: String
  var name: String
  var family: SourceFamily
  var role: SourceRole
  var access: SourceAccess
  var url: URL?
  var notes: String

  static let coreSources: [WeatherDataSource] = [
    WeatherDataSource(
      id: "jma-typhoon",
      name: "JMA台風情報",
      family: .official,
      role: .stormOfficial,
      access: .directWeb,
      url: URL(string: "https://www.jma.go.jp/bosai/map.html#contents=typhoon"),
      notes: "気象庁の公式台風情報。"
    ),
    WeatherDataSource(
      id: "jtwc-warning",
      name: "JTWC警報",
      family: .official,
      role: .stormOfficial,
      access: .directWeb,
      url: URL(string: "https://www.metoc.navy.mil/jtwc/jtwc.html"),
      notes: "JTWCの台風警報と熱帯擾乱プロダクト。"
    ),
    WeatherDataSource(
      id: "gfs-gefs",
      name: "GFS / GEFS",
      family: .model,
      role: .globalModel,
      access: .directProduct,
      url: URL(string: "https://nomads.ncep.noaa.gov/"),
      notes: "主要な全球モデルとアンサンブル資料。重いGRIB処理は任意機能として扱います。"
    ),
    WeatherDataSource(
      id: "ecmwf-aifs",
      name: "ECMWF IFS / AIFS / EPS",
      family: .model,
      role: .globalModel,
      access: .directProduct,
      url: URL(string: "https://charts.ecmwf.int/"),
      notes: "ECMWFの物理モデルとAIガイダンス。利用条件とライセンスを尊重します。"
    ),
    WeatherDataSource(
      id: "aigfs",
      name: "AIGFS",
      family: .model,
      role: .globalModel,
      access: .directProduct,
      url: URL(string: "https://www.tropicaltidbits.com/analysis/models/"),
      notes: "公開プロダクトが利用できる範囲のAI補助GFS系ガイダンス。"
    ),
    WeatherDataSource(
      id: "icon",
      name: "ICON",
      family: .model,
      role: .globalModel,
      access: .directProduct,
      url: URL(string: "https://www.dwd.de/"),
      notes: "DWD ICONの全球ガイダンス。端末では軽量な公開プロダクトまたは準備済み進路バンドルを使います。"
    ),
    WeatherDataSource(
      id: "gefs-hgefs",
      name: "GEFS / HGEFS",
      family: .model,
      role: .globalModel,
      access: .directProduct,
      url: URL(string: "https://nomads.ncep.noaa.gov/"),
      notes: "GFSアンサンブルとハイブリッドアンサンブル資料。重い生データは進路バンドルへ事前変換します。"
    ),
    WeatherDataSource(
      id: "jma-gsm-msm",
      name: "JMA GSM / MSM",
      family: .model,
      role: .regionalModel,
      access: .directProduct,
      url: URL(string: "https://www.jma.go.jp/"),
      notes: "日本域のガイダンス。重い生データより公式の軽量プロダクトを優先します。"
    ),
    WeatherDataSource(
      id: "himawari",
      name: "ひまわり衛星",
      family: .satellite,
      role: .satelliteImage,
      access: .directImage,
      url: URL(string: "https://www.jma.go.jp/bosai/map.html#contents=himawari"),
      notes: "可視、赤外、水蒸気画像。"
    ),
    WeatherDataSource(
      id: "tropical-tidbits",
      name: "Tropical Tidbits",
      family: .model,
      role: .modelChart,
      access: .directImage,
      url: URL(string: "https://www.tropicaltidbits.com/analysis/models/"),
      notes: "公開アクセスが許される範囲で使うモデル図の参照元。"
    ),
    WeatherDataSource(
      id: "cimss-ssec",
      name: "CIMSS / SSEC",
      family: .satellite,
      role: .structureAnalysis,
      access: .directWeb,
      url: URL(string: "https://tropic.ssec.wisc.edu/"),
      notes: "客観強度解析、水蒸気、流向、構造解析の参照プロダクト。"
    )
  ]
}

enum SourceFamily: String, Hashable, Codable, CaseIterable {
  case official
  case model
  case satellite
  case marine

  var title: String {
    switch self {
    case .official: "公式"
    case .model: "モデル"
    case .satellite: "衛星"
    case .marine: "海況"
    }
  }
}

enum SourceRole: String, Hashable, Codable {
  case stormOfficial
  case globalModel
  case regionalModel
  case modelChart
  case satelliteImage
  case structureAnalysis
  case marineRisk
}

enum SourceAccess: String, Hashable, Codable {
  case directWeb
  case directImage
  case directProduct

  var title: String {
    switch self {
    case .directWeb: "Web直接参照"
    case .directImage: "画像直接参照"
    case .directProduct: "プロダクト直接参照"
    }
  }
}
