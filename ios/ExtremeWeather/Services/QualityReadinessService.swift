import Combine
import Foundation
import Network
import UIKit

enum ForecastArchiveStore {
  private static let storageKey = "extremeWeather.quality.forecastArchive.v1"
  private static let maximumEntries = 240

  static func record(_ snapshot: ExtremeWeatherDashboardSnapshot) {
    let entry = ForecastArchiveEntry(
      id: UUID(),
      generatedAt: snapshot.generatedAt,
      locationName: snapshot.location.name,
      latitude: snapshot.location.latitude,
      longitude: snapshot.location.longitude,
      sourceName: snapshot.metadata.sourceName,
      datasetName: snapshot.metadata.datasetName,
      dataTime: snapshot.metadata.dataTime,
      validUntil: snapshot.metadata.validUntil,
      cacheState: snapshot.metadata.cacheState,
      freshness: snapshot.metadata.freshness,
      missingState: snapshot.metadata.missingState,
      failureReason: snapshot.metadata.failureReason,
      hazards: snapshot.hazards
    )
    var entries = load()
    if let first = entries.first,
       first.locationName == entry.locationName,
       first.sourceName == entry.sourceName,
       first.dataTime == entry.dataTime {
      entries[0] = entry
    } else {
      entries.insert(entry, at: 0)
    }
    entries = Array(entries.prefix(maximumEntries))
    guard let data = try? JSONEncoder().encode(entries) else { return }
    UserDefaults.standard.set(data, forKey: storageKey)
  }

  static func load() -> [ForecastArchiveEntry] {
    guard let data = UserDefaults.standard.data(forKey: storageKey),
          let entries = try? JSONDecoder().decode([ForecastArchiveEntry].self, from: data) else {
      return []
    }
    return entries
  }

  static func clear() {
    UserDefaults.standard.removeObject(forKey: storageKey)
  }
}

@MainActor
final class QualityReadinessService: ObservableObject {
  @Published private(set) var forecastArchive: [ForecastArchiveEntry] = []
  @Published private(set) var notificationSummary = NotificationVerificationSummary(
    confirmed: 0, falseAlarms: 0, uncertain: 0, unrated: 0
  )
  @Published private(set) var runtime = QualityRuntimeSnapshot(
    refreshedAt: Date(), networkStatus: "確認中", isLowPowerModeEnabled: ProcessInfo.processInfo.isLowPowerModeEnabled,
    thermalState: qualityThermalStateText(ProcessInfo.processInfo.thermalState), uptime: ProcessInfo.processInfo.systemUptime,
    cacheBytes: 0, applicationSupportBytes: 0, lastMemoryWarningAt: nil
  )
  @Published private(set) var message: String?

  let sources = DataSourceGovernanceEntry.majorSources

  private let pathMonitor = NWPathMonitor()
  private let pathQueue = DispatchQueue(label: "ExtremeWeather.QualityNetwork")
  private var memoryWarningObserver: NSObjectProtocol?

  init() {
    pathMonitor.pathUpdateHandler = { [weak self] path in
      let text: String
      if path.status != .satisfied {
        text = "切断"
      } else if path.usesInterfaceType(.wifi) {
        text = "Wi-Fi"
      } else if path.usesInterfaceType(.cellular) {
        text = "モバイル回線"
      } else {
        text = "接続中"
      }
      Task { @MainActor [weak self] in
        self?.runtime.networkStatus = text
      }
    }
    pathMonitor.start(queue: pathQueue)
    memoryWarningObserver = NotificationCenter.default.addObserver(
      forName: UIApplication.didReceiveMemoryWarningNotification,
      object: nil,
      queue: .main
    ) { [weak self] _ in
      Task { @MainActor [weak self] in
        self?.runtime.lastMemoryWarningAt = Date()
      }
    }
  }

  deinit {
    pathMonitor.cancel()
    if let memoryWarningObserver {
      NotificationCenter.default.removeObserver(memoryWarningObserver)
    }
  }

  func refresh() async {
    forecastArchive = ForecastArchiveStore.load()
    let history = await ExtremeWeatherNotificationStore.shared.currentHistory()
    notificationSummary = NotificationVerificationSummary(
      confirmed: history.filter { $0.feedback == .confirmed }.count,
      falseAlarms: history.filter { $0.feedback == .falseAlarm }.count,
      uncertain: history.filter { $0.feedback == .uncertain }.count,
      unrated: history.filter { $0.feedback == nil }.count
    )

    let sizes = await Task.detached(priority: .utility) {
      (Self.directorySize(.cachesDirectory), Self.directorySize(.applicationSupportDirectory))
    }.value
    runtime.refreshedAt = Date()
    runtime.isLowPowerModeEnabled = ProcessInfo.processInfo.isLowPowerModeEnabled
    runtime.thermalState = qualityThermalStateText(ProcessInfo.processInfo.thermalState)
    runtime.uptime = ProcessInfo.processInfo.systemUptime
    runtime.cacheBytes = sizes.0
    runtime.applicationSupportBytes = sizes.1
  }

  func clearTemporaryCaches() async {
    do {
      URLCache.shared.removeAllCachedResponses()
      let manager = FileManager.default
      if let cacheDirectory = manager.urls(for: .cachesDirectory, in: .userDomainMask).first {
        for url in try manager.contentsOfDirectory(at: cacheDirectory, includingPropertiesForKeys: nil) {
          try manager.removeItem(at: url)
        }
      }
      message = "一時キャッシュを削除しました。予報台帳とセルフ観測履歴は保持しています。"
    } catch {
      message = "一時キャッシュを完全に削除できませんでした: \(error.localizedDescription)"
    }
    await refresh()
  }

  func clearForecastArchive() {
    ForecastArchiveStore.clear()
    forecastArchive = []
    message = "保存済みの過去予報台帳を消去しました。"
  }

  private nonisolated static func directorySize(_ directory: FileManager.SearchPathDirectory) -> Int64 {
    let manager = FileManager.default
    guard let root = manager.urls(for: directory, in: .userDomainMask).first,
          let enumerator = manager.enumerator(
            at: root,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
          ) else { return 0 }
    var total: Int64 = 0
    for case let url as URL in enumerator {
      guard let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
            values.isRegularFile == true else { continue }
      total += Int64(values.fileSize ?? 0)
    }
    return total
  }

}

private func qualityThermalStateText(_ state: ProcessInfo.ThermalState) -> String {
  switch state {
  case .nominal: "通常"
  case .fair: "やや高温"
  case .serious: "高温・負荷軽減推奨"
  case .critical: "危険・処理停止推奨"
  @unknown default: "不明"
  }
}
