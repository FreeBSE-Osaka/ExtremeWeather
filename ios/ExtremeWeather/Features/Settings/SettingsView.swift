import SwiftUI

struct SettingsView: View {
  @Environment(\.weatherAPIClient) private var api
  @AppStorage("appLanguage") private var appLanguageRaw = AppLanguage.japanese.rawValue
  @AppStorage("forecastTrackBundleURL") private var forecastTrackBundleURL = ""
  @AppStorage("forecastTrackBundleURL.gfs") private var gfsTrackBundleURL = ""
  @AppStorage("forecastTrackBundleURL.ecmwfIFS") private var ecmwfIFSTrackBundleURL = ""
  @AppStorage("forecastTrackBundleURL.aigfs") private var aigfsTrackBundleURL = ""
  @AppStorage("forecastTrackBundleURL.ecmwfAIFS") private var ecmwfAIFSTrackBundleURL = ""
  @AppStorage("forecastTrackBundleURL.icon") private var iconTrackBundleURL = ""
  @AppStorage("forecastTrackBundleURL.gefs") private var gefsTrackBundleURL = ""
  @AppStorage("forecastTrackBundleURL.hgefs") private var hgefsTrackBundleURL = ""
  @AppStorage("forecastTrackBundleURL.gsm") private var gsmTrackBundleURL = ""
  @State private var detailMode = true
  @State private var officialFirstGate = true
  @State private var directSourceMode = true
  @State private var showAdvancedOverrides = false
  @State private var cacheStatus: ForecastTrackCacheStatus?
  @State private var cacheMessage: String?
  @State private var sourceCheckPhase: SettingsCheckPhase = .idle
  @State private var sourceCount = 0
  @State private var sourceCheckedAt: Date?
  @State private var gribCheckPhase: SettingsCheckPhase = .idle
  @State private var gribMetadata: NOMADSGFSWindMetadata?
  @State private var gribSeriesManifest: NOMADSGFSWindSeriesManifest?
  @State private var gribSeriesProgress: NOMADSGFSWindSeriesProgress?

  var body: some View {
    Form {
      Section(appLanguageRaw == AppLanguage.english.rawValue ? "Language" : "言語") {
        Picker(appLanguageRaw == AppLanguage.english.rawValue ? "App language" : "アプリの言語", selection: $appLanguageRaw) {
          ForEach(AppLanguage.allCases) { language in
            Text(language.displayName).tag(language.rawValue)
          }
        }
        .pickerStyle(.segmented)

        Text(appLanguageRaw == AppLanguage.english.rawValue
          ? "Main navigation switches immediately. Full-screen weather products retain official source terminology."
          : "主要ナビゲーションはすぐに切り替わります。気象プロダクト内では公式資料の用語を維持します。")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }

      MonitoringLocationSettingsSection()

      Section("表示") {
        Toggle("詳細表示", isOn: $detailMode)
        Toggle("公式情報を優先", isOn: $officialFirstGate)
      }

      Section("データ") {
        Toggle("iPhone単独取得", isOn: $directSourceMode)
        LabeledContent("公式進路", value: "JTWC/JMA 直接取得")
        LabeledContent("モデル進路", value: automaticModelStatus)
        LabeledContent("古いモデル", value: "時刻を表示して区別")
        LabeledContent("未取得モデル", value: "未取得として表示")
        LabeledContent("ローカルサーバー", value: "不要")
      }

      Section("取得元チェック") {
        LabeledContent("参照カタログ", value: sourceCount > 0 ? "\(sourceCount)件" : "未確認")
        if let sourceCheckedAt {
          LabeledContent("確認時刻", value: sourceCheckedAt.formatted(date: .omitted, time: .shortened))
        }
        Button {
          checkDataSources()
        } label: {
          if sourceCheckPhase == .checking {
            Label("確認中", systemImage: "arrow.triangle.2.circlepath")
          } else {
            Label("取得元を確認", systemImage: "checkmark.shield")
          }
        }
        .disabled(sourceCheckPhase == .checking)

        if let message = sourceCheckPhase.message {
          Text(message)
            .font(.footnote)
            .foregroundStyle(sourceCheckPhase.isFailure ? .red : .secondary)
        }
      }

      Section("モデル自動取得") {
        LabeledContent("GFS / GEFS", value: "自動取得候補")
        LabeledContent("ECMWF IFS / AIFS", value: "自動取得候補")
        LabeledContent("AIGFS", value: "自動取得候補")
        LabeledContent("ICON", value: "自動取得候補")
        LabeledContent("HGEFS", value: "自動取得候補")
        Text("通常はここで操作しません。アプリ内プリセットがある場合は自動で読み込み、取れないモデルは未取得として表示します。")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }

      Section("風データ: GFS GRIB準備") {
        Text("Windyに近い風場描画へ進めるための取得確認です。ここではNOMADS GFSの10m風GRIB2を保存し、時系列キャッシュを作ります。表示への反映は次の段階です。")
          .font(.footnote)
          .foregroundStyle(.secondary)

        if let gribMetadata {
          LabeledContent("保存サイズ", value: byteText(Int64(gribMetadata.byteCount)))
          LabeledContent("モデル初期値", value: gribRunText(gribMetadata))
          LabeledContent("取得時刻", value: gribMetadata.fetchedAt.formatted(date: .numeric, time: .shortened))
          LabeledContent("GRIB確認", value: gribMetadata.isLikelyGRIB2 ? "OK" : "未確認")
        } else {
          LabeledContent("保存済みGRIB", value: "なし")
        }

        if let gribSeriesManifest {
          LabeledContent("時系列GRIB", value: "\(gribSeriesManifest.records.count)本 / \(gribSeriesManifest.forecastHourRangeText)")
          LabeledContent("時系列サイズ", value: byteText(Int64(gribSeriesManifest.totalByteCount)))
          LabeledContent("時系列取得", value: gribSeriesManifest.fetchedAt.formatted(date: .numeric, time: .shortened))
        } else {
          LabeledContent("時系列GRIB", value: "なし")
        }

        if let gribSeriesProgress, gribSeriesProgress.total > 0 {
          ProgressView(value: gribSeriesProgress.fraction) {
            Text("時系列取得 \(gribSeriesProgress.completed)/\(gribSeriesProgress.total)")
          } currentValueLabel: {
            Text(progressText(gribSeriesProgress))
          }
        }

        Button {
          fetchGFSWindGRIB()
        } label: {
          if gribCheckPhase == .checking {
            Label("取得中", systemImage: "arrow.triangle.2.circlepath")
          } else {
            Label("GFS GRIB取得テスト", systemImage: "wind")
          }
        }
        .disabled(gribCheckPhase == .checking)

        Button {
          fetchGFSWindSeries(hours: NOMADSGFSWindStore.shortForecastHours)
        } label: {
          if gribCheckPhase == .checking {
            Label("時系列取得中", systemImage: "arrow.triangle.2.circlepath")
          } else {
            Label("GFS 0〜24h時系列取得", systemImage: "clock.arrow.circlepath")
          }
        }
        .disabled(gribCheckPhase == .checking)

        Button {
          fetchGFSWindSeries(hours: NOMADSGFSWindStore.twoWeekForecastHours)
        } label: {
          Label("GFS 0〜384h時系列取得", systemImage: "calendar.badge.clock")
        }
        .disabled(gribCheckPhase == .checking)

        if gribMetadata != nil || gribSeriesManifest != nil {
          Button("GRIBキャッシュを消去", role: .destructive) {
            clearGFSWindGRIB()
          }
        }

        if let message = gribCheckPhase.message {
          Text(message)
            .font(.footnote)
            .foregroundStyle(gribCheckPhase.isFailure ? .red : .secondary)
        }
      }

      Section("上級者向け進路バンドル上書き") {
        DisclosureGroup("手動URL上書き", isExpanded: $showAdvancedOverrides) {
          TextField("共通進路バンドル HTTPS URL", text: $forecastTrackBundleURL)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            .autocorrectionDisabled()
          ModelBundleField(title: "GFS", text: $gfsTrackBundleURL)
          ModelBundleField(title: "ECMWF IFS", text: $ecmwfIFSTrackBundleURL)
          ModelBundleField(title: "AIGFS", text: $aigfsTrackBundleURL)
          ModelBundleField(title: "ECMWF-AIFS", text: $ecmwfAIFSTrackBundleURL)
          ModelBundleField(title: "ICON", text: $iconTrackBundleURL)
          ModelBundleField(title: "GEFS", text: $gefsTrackBundleURL)
          ModelBundleField(title: "HGEFS", text: $hgefsTrackBundleURL)
          ModelBundleField(title: "JMA GSM / MSM", text: $gsmTrackBundleURL)
        }
      }

      Section("進路バンドル") {
        Text("通常は入力不要です。空欄でもJTWC/JMAの公式進路を直接読みます。モデル別URLは、内蔵プリセット以外の進路バンドルJSONを重ねたい時だけ使う上級者向けの上書き欄です。")
          .font(.footnote)
          .foregroundStyle(.secondary)
        if hasAnyModelURL {
          Button("URLを消去", role: .destructive) {
            clearURLs()
          }
        }
      }

      Section("ローカル進路キャッシュ") {
        if let cacheStatus, cacheStatus.hasCache {
          LabeledContent("保存済み進路", value: "\(cacheStatus.trackCount)本")
          if let generatedAt = cacheStatus.generatedAt {
            LabeledContent("生成時刻", value: generatedAt.formatted(date: .numeric, time: .shortened))
          }
          if let modifiedAt = cacheStatus.modifiedAt {
            LabeledContent("保存時刻", value: modifiedAt.formatted(date: .numeric, time: .shortened))
          }
          LabeledContent("サイズ", value: byteText(cacheStatus.fileSize))
          Button("進路キャッシュを消去", role: .destructive) {
            clearTrackCache()
          }
        } else {
          LabeledContent("保存済み進路", value: "なし")
        }

        if let cacheMessage {
          Text(cacheMessage)
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
      }

      Section {
        Text("ExtremeWeatherは公式情報、モデル資料、衛星画像、海況参考情報を分けて扱います。進路や警戒の表現は公式情報を優先します。")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }
    .navigationTitle(appLanguageRaw == AppLanguage.english.rawValue ? "Settings" : "設定")
    .task {
      refreshCacheStatus()
      refreshGRIBStatus()
    }
  }

  private var hasAnyModelURL: Bool {
    [
      forecastTrackBundleURL,
      gfsTrackBundleURL,
      ecmwfIFSTrackBundleURL,
      aigfsTrackBundleURL,
      ecmwfAIFSTrackBundleURL,
      iconTrackBundleURL,
      gefsTrackBundleURL,
      hgefsTrackBundleURL,
      gsmTrackBundleURL
    ].contains { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
  }

  private var automaticModelStatus: String {
    let count = ForecastTrackEndpointCatalog.automaticEndpoints.count
    if count > 0 {
      return "\(count)件の自動プリセット"
    }
    return "公式直接取得 + モデルプリセット"
  }

  private func clearURLs() {
    forecastTrackBundleURL = ""
    gfsTrackBundleURL = ""
    ecmwfIFSTrackBundleURL = ""
    aigfsTrackBundleURL = ""
    ecmwfAIFSTrackBundleURL = ""
    iconTrackBundleURL = ""
    gefsTrackBundleURL = ""
    hgefsTrackBundleURL = ""
    gsmTrackBundleURL = ""
  }

  private func refreshCacheStatus() {
    cacheStatus = ForecastTrackStore.cacheStatus()
  }

  private func clearTrackCache() {
    do {
      try ForecastTrackStore.clearCache()
      cacheMessage = "保存済みのモデル進路を消去しました。"
    } catch {
      cacheMessage = error.localizedDescription
    }
    refreshCacheStatus()
  }

  private func checkDataSources() {
    sourceCheckPhase = .checking
    Task {
      do {
        let sources = try await api.fetchDataSources()
        await MainActor.run {
          sourceCount = sources.count
          sourceCheckedAt = Date()
          sourceCheckPhase = .success("取得元カタログを確認しました。実際の公式情報やモデルデータは各画面で最新取得します。")
        }
      } catch {
        await MainActor.run {
          sourceCheckPhase = .failed(error.localizedDescription)
        }
      }
    }
  }

  private func refreshGRIBStatus() {
    gribMetadata = NOMADSGFSWindStore.cachedMetadata()
    gribSeriesManifest = NOMADSGFSWindStore.cachedSeriesManifest()
  }

  private func fetchGFSWindGRIB() {
    gribCheckPhase = .checking
    Task {
      do {
        let metadata = try await NOMADSGFSWindStore.fetchLatestSubset()
        await MainActor.run {
          gribMetadata = metadata
          gribCheckPhase = .success("GFS 10m風GRIB2を取得しました。次はこのファイルをデコードして風レイヤーへ接続します。")
        }
      } catch {
        await MainActor.run {
          gribCheckPhase = .failed(error.localizedDescription)
          refreshGRIBStatus()
        }
      }
    }
  }

  private func clearGFSWindGRIB() {
    do {
      try NOMADSGFSWindStore.clearCache()
      gribMetadata = nil
      gribSeriesManifest = nil
      gribSeriesProgress = nil
      gribCheckPhase = .success("GFS風GRIBキャッシュを消去しました。")
    } catch {
      gribCheckPhase = .failed(error.localizedDescription)
    }
  }

  private func gribRunText(_ metadata: NOMADSGFSWindMetadata) -> String {
    let runDate = metadata.runDate.formatted(date: .numeric, time: .omitted)
    return "\(runDate) \(String(format: "%02d", metadata.cycleHourUTC))Z +\(metadata.forecastHour)h"
  }

  private func fetchGFSWindSeries(hours: [Int]) {
    gribCheckPhase = .checking
    gribSeriesProgress = NOMADSGFSWindSeriesProgress(completed: 0, total: hours.count, currentForecastHour: hours.first, downloadedBytes: 0)
    Task {
      do {
        let manifest = try await NOMADSGFSWindStore.fetchLatestSeries(forecastHours: hours) { progress in
          await MainActor.run {
            gribSeriesProgress = progress
          }
        }
        await MainActor.run {
          gribSeriesManifest = manifest
          gribMetadata = manifest.records.first ?? gribMetadata
          gribSeriesProgress = nil
          gribCheckPhase = .success("GFS時系列GRIBを取得しました。\(manifest.records.count)本 / \(manifest.forecastHourRangeText)")
        }
      } catch {
        await MainActor.run {
          gribSeriesProgress = nil
          gribCheckPhase = .failed(error.localizedDescription)
          refreshGRIBStatus()
        }
      }
    }
  }

  private func progressText(_ progress: NOMADSGFSWindSeriesProgress) -> String {
    var parts = [byteText(Int64(progress.downloadedBytes))]
    if let hour = progress.currentForecastHour {
      parts.append("+\(hour)h")
    }
    return parts.joined(separator: " / ")
  }

  private func byteText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }
}

private enum SettingsCheckPhase: Equatable {
  case idle
  case checking
  case success(String)
  case failed(String)

  var message: String? {
    switch self {
    case .idle, .checking:
      return nil
    case .success(let message), .failed(let message):
      return message
    }
  }

  var isFailure: Bool {
    if case .failed = self {
      return true
    }
    return false
  }
}

private struct ModelBundleField: View {
  var title: String
  @Binding var text: String

  var body: some View {
    TextField("\(title) 進路バンドルURL", text: $text)
      .textInputAutocapitalization(.never)
      .keyboardType(.URL)
      .autocorrectionDisabled()
  }
}

#Preview {
  NavigationStack {
    SettingsView()
  }
}
