import Foundation

struct StormDetail: Hashable, Codable {
  var summary: StormSummary
  var officialNote: String
  var modelNote: String
  var nextWatchItems: [String]
  var assets: StormAssets

  static func live(for summary: StormSummary) -> StormDetail {
    StormDetail(
      summary: summary,
      officialNote: officialNote(for: summary),
      modelNote: modelNote(for: summary),
      nextWatchItems: watchItems(for: summary),
      assets: StormAssets(
        modelMapURL: nil,
        satelliteURL: nil,
        publicCardURL: nil
      )
    )
  }

  static func preview(for summary: StormSummary) -> StormDetail {
    StormDetail(
      summary: summary,
      officialNote: "公開判断では気象庁・JTWCなどの公式情報を最優先します。",
      modelNote: "各種モデルは参考資料です。欠損や古いランは補完せず、利用不可または古い情報として表示します。",
      nextWatchItems: [
        "公式情報の更新",
        "モデル初期時刻と鮮度",
        "衛星画像での構造変化",
        "海況・航空・船舶への影響"
      ],
      assets: StormAssets(
        modelMapURL: nil,
        satelliteURL: nil,
        publicCardURL: nil
      )
    )
  }

  private static func officialNote(for summary: StormSummary) -> String {
    switch summary.officialStatus {
    case .typhoon, .tropicalStorm, .tropicalDepression:
      if summary.id.lowercased().hasPrefix("jma-") {
        "気象庁公式台風情報を表示しています。位置・中心気圧・最大風速は気象庁の最新JSON由来です。"
      } else {
        "米軍合同台風警報センターの警報本文を優先して表示しています。位置・中心気圧・最大風速は警報更新で変わるため、カードの値は最新取得時点の公式テキスト由来です。"
      }
    case .invest:
      "米軍合同台風警報センターABPWの熱帯擾乱情報です。まだ番号付き警報の進路ではないため、発達可能性と現況を分けて扱います。"
    case .watch:
      "公式番号が付く前の監視対象です。公式確認前の段階では、台風扱いとして強く表示しません。"
    case .extratropical:
      "温帯低気圧化後の監視対象です。熱帯低気圧としての表示とは分けて扱います。"
    }
  }

  private static func modelNote(for summary: StormSummary) -> String {
    switch summary.officialStatus {
    case .typhoon, .tropicalStorm, .tropicalDepression:
      if summary.id.lowercased().hasPrefix("jma-") {
        "進路タブでは気象庁公式進路を表示します。米軍合同台風警報センターや公開進路バンドルが新鮮に取れる場合だけ補助線として追加します。"
      } else {
        "進路タブでは米軍合同台風警報センターの警報進路を基準線として表示します。気象庁公式進路や公開進路バンドルが新鮮に取れる場合だけ補助線として追加します。"
      }
    case .invest:
        "熱帯擾乱段階ではモデル差が大きくなりやすいため、番号付き警報が出るまでは進路線よりも発達可能性と次回ABPW更新を重視します。"
    case .watch, .extratropical:
      "利用できるモデル資料がない場合は補完せず、取得不可または古い情報として扱います。"
    }
  }

  private static func watchItems(for summary: StormSummary) -> [String] {
    var items = [
      "米軍合同台風警報センター/気象庁の次回公式更新",
      "位置・中心気圧・最大風速の変化",
      "衛星画像での雲域と中心の重なり",
      "海況・航空・船舶への影響"
    ]

    if summary.officialStatus == .invest {
      items.insert("TCFAまたは番号付き警報への昇格", at: 1)
    }
    if summary.riskTags.contains(.modelSpread) {
      items.append("モデル差が縮小するか")
    }
    return items
  }
}

struct StormAssets: Hashable, Codable {
  var modelMapURL: URL?
  var satelliteURL: URL?
  var publicCardURL: URL?
}
