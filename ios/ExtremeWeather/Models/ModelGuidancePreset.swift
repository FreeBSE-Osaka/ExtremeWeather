import Foundation

struct ModelGuidancePreset: Identifiable, Hashable {
  enum TrackStatus: String, Hashable {
    case directOfficial
    case automaticBundle
    case chartReference
    case planned

    var title: String {
      switch self {
      case .directOfficial: "公式を直接取得"
      case .automaticBundle: "自動進路バンドル"
      case .chartReference: "図表参照"
      case .planned: "準備中"
      }
    }
  }

  var id: String
  var title: String
  var subtitle: String
  var status: TrackStatus
  var url: URL?
  var note: String
  var acquisitionPath: String
  var missingReason: String

  static let corePresets: [ModelGuidancePreset] = [
    ModelGuidancePreset(
      id: "jtwc",
      title: "米軍JTWC公式",
      subtitle: "警報進路",
      status: .directOfficial,
      url: URL(string: "https://www.metoc.navy.mil/jtwc/jtwc.html"),
      note: "警報本文をアプリが直接読み、進路点へ変換します。",
      acquisitionPath: "警報テキスト -> 座標抽出 -> 進路線",
      missingReason: "警報本文に有効な進路点がない、または通信失敗。"
    ),
    ModelGuidancePreset(
      id: "jma",
      title: "気象庁公式",
      subtitle: "気象庁台風情報",
      status: .directOfficial,
      url: URL(string: "https://www.jma.go.jp/bosai/map.html#contents=typhoon"),
      note: "新鮮な公式JSONが取れる時だけ重ねます。古い事例は表示しません。",
      acquisitionPath: "JMA台風JSON -> 鮮度確認 -> 公式進路線",
      missingReason: "現在有効な台風JSONがない、または古い事例として除外中。"
    ),
    ModelGuidancePreset(
      id: "gfs",
      title: "GFS",
      subtitle: "NOAA全球モデル",
      status: .automaticBundle,
      url: URL(string: "https://nomads.ncep.noaa.gov/"),
      note: "軽量進路バンドルがあれば進路線、未登録時はNCEP TCVitalsの初期中心を直接取得します。",
      acquisitionPath: "進路バンドル優先 -> NCEP TCVitals -> 初期中心",
      missingReason: "GFS進路線バンドルが未登録。NCEP TCVitalsで初期中心だけ取得できます。"
    ),
    ModelGuidancePreset(
      id: "gefs",
      title: "GEFS / HGEFS",
      subtitle: "アンサンブル/ハイブリッドアンサンブル",
      status: .automaticBundle,
      url: URL(string: "https://nomads.ncep.noaa.gov/"),
      note: "代表線や確率帯の進路バンドルがあれば重ね、未登録時はNCEP TCVitalsの初期中心を直接取得します。",
      acquisitionPath: "進路バンドル優先 -> NCEP TCVitals -> 初期中心",
      missingReason: "GEFS/HGEFS進路線バンドルが未登録。NCEP TCVitalsで初期中心だけ取得できます。"
    ),
    ModelGuidancePreset(
      id: "ecmwf-ifs",
      title: "ECMWF IFS",
      subtitle: "物理モデル",
      status: .automaticBundle,
      url: URL(string: "https://charts.ecmwf.int/"),
      note: "利用条件に従い、アプリ内では軽量進路バンドルまたは自動進路JSONがある時だけ進路線化します。",
      acquisitionPath: "進路バンドル/自動進路JSON -> 進路線",
      missingReason: "ECMWF IFSのiOS用進路バンドルまたは自動進路JSONが未登録。"
    ),
    ModelGuidancePreset(
      id: "ecmwf-aifs",
      title: "ECMWF-AIFS",
      subtitle: "AIモデル",
      status: .automaticBundle,
      url: URL(string: "https://charts.ecmwf.int/"),
      note: "公開可能な軽量進路バンドルまたは自動進路JSONがある時に表示します。",
      acquisitionPath: "進路バンドル/自動進路JSON -> 進路線",
      missingReason: "ECMWF-AIFSのiOS用進路バンドルまたは自動進路JSONが未登録。"
    ),
    ModelGuidancePreset(
      id: "aigfs",
      title: "AIGFS",
      subtitle: "AI補助GFS",
      status: .automaticBundle,
      url: URL(string: "https://www.tropicaltidbits.com/analysis/models/"),
      note: "座標列に整理済みの進路バンドルまたは自動進路JSONがある時に表示します。",
      acquisitionPath: "進路バンドル/自動進路JSON -> 進路線",
      missingReason: "AIGFSを座標列として読める進路バンドルまたは自動進路JSONが未登録。"
    ),
    ModelGuidancePreset(
      id: "icon",
      title: "ICON",
      subtitle: "DWD全球モデル",
      status: .automaticBundle,
      url: URL(string: "https://www.dwd.de/"),
      note: "iPhoneでは重い格子処理を避け、軽量進路バンドルまたは自動進路JSONを進路線として読みます。",
      acquisitionPath: "進路バンドル/自動進路JSON -> 進路線",
      missingReason: "ICONのiOS用進路バンドルまたは自動進路JSONが未登録。"
    ),
    ModelGuidancePreset(
      id: "gsm",
      title: "JMA GSM / MSM",
      subtitle: "日本域ガイダンス",
      status: .automaticBundle,
      url: URL(string: "https://www.jma.go.jp/"),
      note: "公式台風情報とは分け、GSM/MSM由来の軽量進路バンドルまたは自動進路JSONだけを補助線として表示します。",
      acquisitionPath: "進路バンドル/自動進路JSON -> 補助進路線",
      missingReason: "GSM/MSMのiOS用進路バンドルまたは自動進路JSONが未登録。"
    )
  ]
}
