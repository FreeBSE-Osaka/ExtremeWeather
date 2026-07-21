import SwiftUI

struct QualityReadinessView: View {
  @StateObject private var service = QualityReadinessService()
  @State private var showCacheConfirmation = false
  @State private var showArchiveConfirmation = false
  @AppStorage("quality.beta.general") private var betaGeneral = false
  @AppStorage("quality.beta.typhoon") private var betaTyphoon = false
  @AppStorage("quality.beta.expert") private var betaExpert = false
  @AppStorage("quality.beta.smallPhone") private var betaSmallPhone = false
  @AppStorage("quality.beta.largePhone") private var betaLargePhone = false
  @AppStorage("quality.beta.cellular") private var betaCellular = false
  @AppStorage("quality.beta.wifi") private var betaWiFi = false
  @AppStorage("quality.beta.notifications") private var betaNotifications = false

  var body: some View {
    List {
      Section {
        VStack(alignment: .leading, spacing: 7) {
          Label("公開前品質・検証", systemImage: "checkmark.shield")
            .font(.headline)
          Text("取得障害を安全と誤認せず、出典・保存予報・端末状態を確認するための診断画面です。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
      }

      Section("現在の動作環境") {
        LabeledContent("通信", value: service.runtime.networkStatus)
        LabeledContent("低電力モード", value: service.runtime.isLowPowerModeEnabled ? "有効" : "無効")
        LabeledContent("端末温度", value: service.runtime.thermalState)
        LabeledContent("連続稼働", value: durationText(service.runtime.uptime))
        LabeledContent("一時キャッシュ", value: byteText(service.runtime.cacheBytes))
        LabeledContent("アプリ保存データ", value: byteText(service.runtime.applicationSupportBytes))
        if let date = service.runtime.lastMemoryWarningAt {
          LabeledContent("メモリ警告", value: date.formatted(date: .omitted, time: .standard))
            .foregroundStyle(.orange)
        } else {
          LabeledContent("メモリ警告", value: "この起動中はなし")
        }
        Button("診断を更新", systemImage: "arrow.clockwise") {
          Task { await service.refresh() }
        }
        Button("一時キャッシュを削除", systemImage: "trash", role: .destructive) {
          showCacheConfirmation = true
        }
      }

      Section("過去予報の保存") {
        LabeledContent("保存件数", value: "\(service.forecastArchive.count)件")
        if let latest = service.forecastArchive.first {
          ForecastArchiveRow(entry: latest)
          if latest.failureReason != nil || latest.missingState != .complete || latest.freshness == .stale {
            Label("欠損・古いデータ・取得失敗を含むため、解消判定には使いません。", systemImage: "exclamationmark.triangle")
              .font(.footnote)
              .foregroundStyle(.orange)
          }
        } else {
          Text("ダッシュボードを更新すると、予報時刻・危険現象・出典を自動保存します。")
            .foregroundStyle(.secondary)
        }
        DisclosureGroup("直近の保存予報") {
          ForEach(service.forecastArchive.prefix(20)) { entry in
            ForecastArchiveRow(entry: entry)
          }
        }
        .disabled(service.forecastArchive.isEmpty)
        Text("実況観測による自動答え合わせは未接続です。予報同士の比較を『的中』とは数えません。")
          .font(.footnote)
          .foregroundStyle(.secondary)
        if !service.forecastArchive.isEmpty {
          Button("予報台帳を消去", role: .destructive) { showArchiveConfirmation = true }
        }
      }

      Section("通知の利用者評価") {
        LabeledContent("妥当", value: "\(service.notificationSummary.confirmed)件")
        LabeledContent("誤通知", value: "\(service.notificationSummary.falseAlarms)件")
        LabeledContent("判断保留", value: "\(service.notificationSummary.uncertain)件")
        LabeledContent("未評価", value: "\(service.notificationSummary.unrated)件")
        Text("見逃し率を算出するには独立した実況イベント台帳が必要です。現段階では数値を創作しません。")
          .font(.footnote)
          .foregroundStyle(.secondary)
      }

      Section("主要データ取得元") {
        ForEach(service.sources) { source in
          DisclosureGroup {
            LabeledContent("取得", value: source.accessMethod)
            LabeledContent("更新", value: source.updateCadence)
            LabeledContent("出典表示", value: source.attribution)
            LabeledContent("利用条件", value: source.usageTerms)
            LabeledContent("商用利用", value: source.commercialUse)
            LabeledContent("再配布", value: source.redistribution)
            LabeledContent("障害時", value: source.fallback)
            LabeledContent("保存", value: source.cachePolicy)
            if let url = source.termsURL {
              Link("提供元・利用条件を開く", destination: url)
            }
          } label: {
            VStack(alignment: .leading, spacing: 3) {
              Text("\(source.provider) / \(source.product)")
              Label(source.reviewState.rawValue, systemImage: source.reviewState == .reviewed ? "checkmark.circle" : "exclamationmark.circle")
                .font(.caption)
                .foregroundStyle(source.reviewState == .reviewed ? .green : .orange)
            }
          }
        }
      }

      Section("ベータ確認") {
        Toggle("一般利用者", isOn: $betaGeneral)
        Toggle("台風監視利用者", isOn: $betaTyphoon)
        Toggle("気象に詳しい利用者", isOn: $betaExpert)
        Toggle("小画面iPhone", isOn: $betaSmallPhone)
        Toggle("大画面iPhone", isOn: $betaLargePhone)
        Toggle("モバイル回線中心", isOn: $betaCellular)
        Toggle("Wi-Fi中心", isOn: $betaWiFi)
        Toggle("通知多用・通知最小", isOn: $betaNotifications)
        ProgressView(value: betaProgress) {
          Text("確認済み \(Int(betaProgress * 8))/8")
        }
      }

      if let message = service.message {
        Section("操作結果") {
          Text(message).font(.footnote).foregroundStyle(.secondary)
        }
      }
    }
    .navigationTitle("品質・検証")
    .task { await service.refresh() }
    .confirmationDialog("一時キャッシュを削除しますか？", isPresented: $showCacheConfirmation) {
      Button("削除", role: .destructive) { Task { await service.clearTemporaryCaches() } }
    } message: {
      Text("予報台帳、通知履歴、セルフ観測履歴は削除しません。")
    }
    .confirmationDialog("過去予報台帳を削除しますか？", isPresented: $showArchiveConfirmation) {
      Button("削除", role: .destructive) { service.clearForecastArchive() }
    }
  }

  private var betaProgress: Double {
    let values = [betaGeneral, betaTyphoon, betaExpert, betaSmallPhone, betaLargePhone, betaCellular, betaWiFi, betaNotifications]
    return Double(values.filter { $0 }.count) / Double(values.count)
  }

  private func byteText(_ bytes: Int64) -> String {
    ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
  }

  private func durationText(_ interval: TimeInterval) -> String {
    let hours = Int(interval) / 3_600
    let minutes = (Int(interval) % 3_600) / 60
    return "\(hours)時間\(minutes)分"
  }
}

private struct ForecastArchiveRow: View {
  var entry: ForecastArchiveEntry

  var body: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(entry.generatedAt.formatted(date: .numeric, time: .shortened)).font(.subheadline.bold())
        Spacer()
        Text(entry.sourceName).font(.caption).foregroundStyle(.secondary)
      }
      Text("\(entry.locationName) / \(entry.datasetName)")
        .font(.caption)
      Text(entry.hazards.isEmpty ? "顕著な危険現象なし" : entry.hazards.map { "\($0.kind.title) \($0.severity.title)" }.joined(separator: "、"))
        .font(.caption)
      HStack(spacing: 10) {
        Label(entry.cacheState.title, systemImage: "externaldrive")
        Label(entry.freshness.title, systemImage: "clock")
        Label(entry.missingState.title, systemImage: "rectangle.and.text.magnifyingglass")
      }
      .font(.caption2)
      .foregroundStyle(entry.missingState == .complete && entry.freshness != .stale ? Color.secondary : Color.orange)
    }
    .padding(.vertical, 3)
  }
}

#Preview {
  NavigationStack { QualityReadinessView() }
}
