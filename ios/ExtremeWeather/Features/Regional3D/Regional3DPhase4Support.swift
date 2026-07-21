import Network
import SwiftUI

enum Regional3DVerticalScale: String, CaseIterable, Identifiable {
  case actual
  case double
  case fiveTimes
  case structural

  var id: String { rawValue }

  var title: String {
    switch self {
    case .actual: "実高度"
    case .double: "2倍"
    case .fiveTimes: "5倍"
    case .structural: "構造強調"
    }
  }

  var multiplier: Float {
    switch self {
    case .actual: 1
    case .double: 2
    case .fiveTimes: 5
    case .structural: 3
    }
  }

  var isSchematic: Bool { self != .actual }
}

enum Regional3DTimeDomain {
  case observation
  case analysis
  case forecast

  var title: String {
    switch self {
    case .observation: "衛星実況"
    case .analysis: "解析・補間"
    case .forecast: "数値予報"
    }
  }

  var color: Color {
    switch self {
    case .observation: .cyan
    case .analysis: .yellow
    case .forecast: .purple
    }
  }
}

struct Regional3DNetworkSnapshot: Equatable {
  enum Transport: String {
    case wifi
    case cellular
    case wired
    case other
    case offline
    case checking
  }

  var transport: Transport = .checking
  var isConstrained = false
  var isExpensive = false

  var title: String {
    switch transport {
    case .wifi: "Wi-Fi"
    case .cellular: "モバイル回線"
    case .wired: "有線ネットワーク"
    case .other: "その他のネットワーク"
    case .offline: "オフライン"
    case .checking: "接続確認中"
    }
  }

  var detail: String {
    if transport == .offline { return "新規取得はできません" }
    if isConstrained { return "Low Data Mode・省データ設定中" }
    if isExpensive { return "従量制として扱われる接続です" }
    return "通常接続"
  }

  var systemImage: String {
    switch transport {
    case .wifi: "wifi"
    case .cellular: "antenna.radiowaves.left.and.right"
    case .wired: "cable.connector"
    case .offline: "wifi.slash"
    case .other, .checking: "network"
    }
  }
}

@MainActor
final class Regional3DNetworkMonitor: ObservableObject {
  @Published private(set) var snapshot = Regional3DNetworkSnapshot()

  private let monitor = NWPathMonitor()
  private let queue = DispatchQueue(label: "ExtremeWeather.Regional3DNetworkMonitor")

  init() {
    monitor.pathUpdateHandler = { [weak self] path in
      let transport: Regional3DNetworkSnapshot.Transport
      if path.status != .satisfied {
        transport = .offline
      } else if path.usesInterfaceType(.wifi) {
        transport = .wifi
      } else if path.usesInterfaceType(.cellular) {
        transport = .cellular
      } else if path.usesInterfaceType(.wiredEthernet) {
        transport = .wired
      } else {
        transport = .other
      }
      let value = Regional3DNetworkSnapshot(
        transport: transport,
        isConstrained: path.isConstrained,
        isExpensive: path.isExpensive
      )
      Task { @MainActor [weak self] in
        self?.snapshot = value
      }
    }
    monitor.start(queue: queue)
  }

  deinit {
    monitor.cancel()
  }
}

struct Regional3DAcquisitionPlan: Identifiable {
  var id = UUID()
  var model: RegionalForecastModel
  var horizonID: String
  var horizonTitle: String
  var forecastHours: [Int]
  var estimatedBytes: Int
  var cachedBytes: Int
  var cacheIsComplete: Bool
  var reason: String
  var refreshObservation: Bool
}

enum Regional3DAcquisitionEstimator {
  static func estimatedBytes(model: RegionalForecastModel, frameCount: Int) -> Int {
    let bytesPerFrame: Int
    switch model {
    case .gfs: bytesPerFrame = 3_200_000
    case .ecmwfIFS: bytesPerFrame = 7_100_000
    case .ecmwfAIFS: bytesPerFrame = 1_600_000
    case .offline: bytesPerFrame = 0
    }
    return bytesPerFrame * frameCount
  }
}

struct Regional3DAcquisitionConfirmationView: View {
  var plan: Regional3DAcquisitionPlan
  var network: Regional3DNetworkSnapshot
  @Binding var quality: Regional3DRenderQuality
  var onCancel: () -> Void
  var onStart: () -> Void

  var body: some View {
    NavigationStack {
      Form {
        Section("接続") {
          Label(network.title, systemImage: network.systemImage)
          Text(network.detail)
            .foregroundStyle(network.isConstrained || network.isExpensive ? .orange : .secondary)
        }

        Section("取得内容") {
          LabeledContent("モデル", value: modelTitle)
          LabeledContent("予想範囲", value: plan.horizonTitle)
          LabeledContent("対象時刻", value: "\(plan.forecastHours.count)時刻")
          LabeledContent("推定ダウンロード量", value: byteCount(plan.estimatedBytes))
          LabeledContent("保存済み", value: plan.cachedBytes > 0 ? byteCount(plan.cachedBytes) : "なし")
          Label(
            plan.cacheIsComplete ? "必要範囲をキャッシュ済み" : "途中データは次回取得時に再利用します",
            systemImage: plan.cacheIsComplete ? "checkmark.circle.fill" : "arrow.triangle.2.circlepath"
          )
          .foregroundStyle(plan.cacheIsComplete ? .green : .secondary)
        }

        Section("描画品質") {
          Picker("品質", selection: $quality) {
            ForEach(Regional3DRenderQuality.allCases) { option in
              Text(option.title).tag(option)
            }
          }
          .pickerStyle(.segmented)
          Text("品質設定は地図解像度と3Dメッシュ密度に反映されます。予報格子の取得量は変わりません。")
            .font(.caption)
            .foregroundStyle(.secondary)
        }

        if network.transport == .offline, !plan.cacheIsComplete {
          Section {
            Label("オフラインのため新規取得を開始できません", systemImage: "exclamationmark.triangle.fill")
              .foregroundStyle(.orange)
          }
        }
      }
      .navigationTitle("3Dデータ取得の確認")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .cancellationAction) {
          Button("キャンセル", action: onCancel)
        }
        ToolbarItem(placement: .confirmationAction) {
          Button(plan.cacheIsComplete ? "表示" : "取得開始", action: onStart)
            .disabled(network.transport == .offline && !plan.cacheIsComplete)
        }
      }
    }
  }

  private var modelTitle: String {
    switch plan.model {
    case .gfs: "GFS（物理モデル）"
    case .ecmwfIFS: "ECMWF IFS（物理モデル）"
    case .ecmwfAIFS: "ECMWF AIFS Single（AIモデル）"
    case .offline: "オフライン模式"
    }
  }

  private func byteCount(_ count: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(count), countStyle: .file)
  }
}
