import CoreLocation
import MapKit
import SwiftUI

enum MonitoringLocationMode: String, CaseIterable, Identifiable, Codable, Sendable {
  case gps
  case manual

  var id: String { rawValue }

  var title: String {
    switch self {
    case .gps: "GPS"
    case .manual: "手動"
    }
  }
}

struct MonitoringLocationSnapshot: Codable, Equatable, Identifiable, Sendable {
  var mode: MonitoringLocationMode
  var name: String
  var latitude: Double
  var longitude: Double
  var updatedAt: Date
  var isPriority: Bool
  var notificationsEnabled: Bool
  var isTemporary: Bool
  var expiresAt: Date?
  var updateIntervalMinutes: Int

  var id: String {
    if mode == .gps { return "gps-current-location" }
    return String(format: "manual:%.4f:%.4f", latitude, longitude)
  }

  var coordinate: CLLocationCoordinate2D {
    CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
  }

  var coordinateText: String {
    String(format: "%.3f, %.3f", latitude, longitude)
  }

  var isExpired: Bool {
    guard isTemporary, let expiresAt else { return false }
    return expiresAt <= Date()
  }

  init(
    mode: MonitoringLocationMode,
    name: String,
    latitude: Double,
    longitude: Double,
    updatedAt: Date,
    isPriority: Bool = false,
    notificationsEnabled: Bool = true,
    isTemporary: Bool = false,
    expiresAt: Date? = nil,
    updateIntervalMinutes: Int = 60
  ) {
    self.mode = mode
    self.name = name
    self.latitude = latitude
    self.longitude = longitude
    self.updatedAt = updatedAt
    self.isPriority = isPriority
    self.notificationsEnabled = notificationsEnabled
    self.isTemporary = isTemporary
    self.expiresAt = expiresAt
    self.updateIntervalMinutes = updateIntervalMinutes
  }

  private enum CodingKeys: String, CodingKey {
    case mode
    case name
    case latitude
    case longitude
    case updatedAt
    case isPriority
    case notificationsEnabled
    case isTemporary
    case expiresAt
    case updateIntervalMinutes
  }

  init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    mode = try container.decode(MonitoringLocationMode.self, forKey: .mode)
    name = try container.decode(String.self, forKey: .name)
    latitude = try container.decode(Double.self, forKey: .latitude)
    longitude = try container.decode(Double.self, forKey: .longitude)
    updatedAt = try container.decode(Date.self, forKey: .updatedAt)
    isPriority = try container.decodeIfPresent(Bool.self, forKey: .isPriority) ?? false
    notificationsEnabled = try container.decodeIfPresent(Bool.self, forKey: .notificationsEnabled) ?? true
    isTemporary = try container.decodeIfPresent(Bool.self, forKey: .isTemporary) ?? false
    expiresAt = try container.decodeIfPresent(Date.self, forKey: .expiresAt)
    updateIntervalMinutes = try container.decodeIfPresent(Int.self, forKey: .updateIntervalMinutes) ?? 60
  }
}

struct MonitoringLocationCandidate: Identifiable, Hashable {
  var id: String { "\(name)|\(latitude)|\(longitude)" }
  var name: String
  var detail: String
  var latitude: Double
  var longitude: Double
}

@MainActor
final class MonitoringLocationStore: NSObject, ObservableObject, CLLocationManagerDelegate {
  static let shared = MonitoringLocationStore()

  @Published private(set) var snapshot: MonitoringLocationSnapshot?
  @Published private(set) var savedLocations: [MonitoringLocationSnapshot]
  @Published private(set) var authorizationStatus: CLAuthorizationStatus
  @Published private(set) var message: String?

  private let manager = CLLocationManager()
  private let defaults: UserDefaults
  private static let storageKey = "monitoringLocation.snapshot"
  private static let locationsStorageKey = "monitoringLocation.savedLocations.v2"

  private init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    authorizationStatus = manager.authorizationStatus
    let decoder = JSONDecoder()
    var restoredLocations: [MonitoringLocationSnapshot] = []
    if let data = defaults.data(forKey: Self.locationsStorageKey) {
      restoredLocations = (try? decoder.decode([MonitoringLocationSnapshot].self, from: data)) ?? []
    }
    let legacySnapshot: MonitoringLocationSnapshot?
    if let data = defaults.data(forKey: Self.storageKey) {
      legacySnapshot = try? decoder.decode(MonitoringLocationSnapshot.self, from: data)
    } else {
      legacySnapshot = nil
    }
    if restoredLocations.isEmpty, var legacySnapshot {
      legacySnapshot.isPriority = true
      restoredLocations = [legacySnapshot]
    }
    restoredLocations.removeAll(where: { $0.isExpired })
    savedLocations = restoredLocations
    snapshot = legacySnapshot.flatMap { legacy in
      restoredLocations.first(where: { $0.id == legacy.id })
    } ?? restoredLocations.first(where: { $0.isPriority }) ?? restoredLocations.first
    super.init()
    manager.delegate = self
    manager.desiredAccuracy = kCLLocationAccuracyHundredMeters
  }

  func selectMode(_ mode: MonitoringLocationMode) {
    if mode == .gps {
      requestGPSLocation()
    } else if let snapshot {
      save(MonitoringLocationSnapshot(
        mode: .manual,
        name: snapshot.name,
        latitude: snapshot.latitude,
        longitude: snapshot.longitude,
        updatedAt: Date()
      ))
    }
  }

  func requestGPSLocation() {
    message = nil
    switch manager.authorizationStatus {
    case .notDetermined:
      manager.requestWhenInUseAuthorization()
    case .authorizedAlways, .authorizedWhenInUse:
      manager.requestLocation()
    case .denied, .restricted:
      message = "位置情報が許可されていません。手動地点を設定できます。"
    @unknown default:
      message = "位置情報の状態を確認できませんでした。"
    }
  }

  func setManualLocation(_ candidate: MonitoringLocationCandidate) {
    save(MonitoringLocationSnapshot(
      mode: .manual,
      name: candidate.name,
      latitude: candidate.latitude,
      longitude: candidate.longitude,
      updatedAt: Date()
    ))
    message = "監視地点を\(candidate.name)に設定しました。"
  }

  func selectLocation(id: String) {
    guard let location = savedLocations.first(where: { $0.id == id }) else { return }
    snapshot = location
    persist()
    message = "監視地点を\(location.name)に切り替えました。"
  }

  func setPriority(_ enabled: Bool) {
    updateSelected { location in
      location.isPriority = enabled
    }
    if enabled, let selectedID = snapshot?.id {
      for index in savedLocations.indices where savedLocations[index].id != selectedID {
        savedLocations[index].isPriority = false
      }
    }
    persist()
  }

  func setNotificationsEnabled(_ enabled: Bool) {
    updateSelected { $0.notificationsEnabled = enabled }
  }

  func setTemporary(_ enabled: Bool) {
    updateSelected { location in
      location.isTemporary = enabled
      location.expiresAt = enabled ? Date().addingTimeInterval(24 * 60 * 60) : nil
    }
  }

  func setUpdateInterval(minutes: Int) {
    let allowed = [15, 30, 60, 180]
    updateSelected { $0.updateIntervalMinutes = allowed.contains(minutes) ? minutes : 60 }
  }

  func removeLocation(id: String) {
    savedLocations.removeAll(where: { $0.id == id })
    if snapshot?.id == id {
      snapshot = savedLocations.first(where: { $0.isPriority }) ?? savedLocations.first
    }
    if !savedLocations.isEmpty, !savedLocations.contains(where: { $0.isPriority }) {
      savedLocations[0].isPriority = true
      if snapshot?.id == savedLocations[0].id {
        snapshot = savedLocations[0]
      }
    }
    persist()
  }

  func search(_ query: String) async throws -> [MonitoringLocationCandidate] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty else { return [] }
    let request = MKLocalSearch.Request()
    request.naturalLanguageQuery = trimmed
    request.resultTypes = [.address, .pointOfInterest]
    let response = try await MKLocalSearch(request: request).start()
    return response.mapItems.prefix(8).map { item in
      let coordinate = item.placemark.coordinate
      let locality = [
        item.placemark.administrativeArea,
        item.placemark.locality,
        item.placemark.subLocality
      ]
        .compactMap { $0 }
        .filter { !$0.isEmpty }
        .joined(separator: " ")
      return MonitoringLocationCandidate(
        name: item.name ?? locality,
        detail: locality,
        latitude: coordinate.latitude,
        longitude: coordinate.longitude
      )
    }
  }

  nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    let status = manager.authorizationStatus
    Task { @MainActor [weak self] in
      self?.authorizationStatus = status
      if status == .authorizedAlways || status == .authorizedWhenInUse {
        self?.manager.requestLocation()
      }
    }
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let location = locations
      .filter({ $0.horizontalAccuracy >= 0 })
      .min(by: { $0.horizontalAccuracy < $1.horizontalAccuracy }) else {
      return
    }
    let latitude = location.coordinate.latitude
    let longitude = location.coordinate.longitude
    Task { @MainActor [weak self] in
      self?.save(MonitoringLocationSnapshot(
        mode: .gps,
        name: "現在地",
        latitude: latitude,
        longitude: longitude,
        updatedAt: Date()
      ))
      self?.message = "GPSから監視地点を更新しました。"
    }
  }

  nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    let detail = error.localizedDescription
    Task { @MainActor [weak self] in
      self?.message = "現在地を取得できませんでした。\(detail)"
    }
  }

  private func save(_ value: MonitoringLocationSnapshot) {
    var value = value
    if savedLocations.isEmpty {
      value.isPriority = true
    }
    if let index = savedLocations.firstIndex(where: { existing in
      existing.id == value.id || (value.mode == .gps && existing.mode == .gps)
    }) {
      value.isPriority = savedLocations[index].isPriority
      value.notificationsEnabled = savedLocations[index].notificationsEnabled
      value.isTemporary = savedLocations[index].isTemporary
      value.expiresAt = savedLocations[index].expiresAt
      value.updateIntervalMinutes = savedLocations[index].updateIntervalMinutes
      savedLocations[index] = value
    } else {
      savedLocations.append(value)
    }
    snapshot = value
    persist()
  }

  private func updateSelected(_ update: (inout MonitoringLocationSnapshot) -> Void) {
    guard var selected = snapshot else { return }
    update(&selected)
    snapshot = selected
    if let index = savedLocations.firstIndex(where: { $0.id == selected.id }) {
      savedLocations[index] = selected
    }
    persist()
  }

  private func persist() {
    let encoder = JSONEncoder()
    if let snapshot, let data = try? encoder.encode(snapshot) {
      defaults.set(data, forKey: Self.storageKey)
    } else {
      defaults.removeObject(forKey: Self.storageKey)
    }
    if let data = try? encoder.encode(savedLocations) {
      defaults.set(data, forKey: Self.locationsStorageKey)
    }
  }
}

struct MonitoringLocationSettingsSection: View {
  @StateObject private var store = MonitoringLocationStore.shared
  @State private var mode: MonitoringLocationMode = .gps
  @State private var query = ""
  @State private var candidates: [MonitoringLocationCandidate] = []
  @State private var isSearching = false
  @State private var searchMessage: String?

  var body: some View {
    Section("監視地点") {
      Picker("地点の決め方", selection: $mode) {
        ForEach(MonitoringLocationMode.allCases) { mode in
          Text(mode.title).tag(mode)
        }
      }
      .pickerStyle(.segmented)
      .onChange(of: mode) { _, next in
        store.selectMode(next)
      }

      if mode == .gps {
        Button {
          store.requestGPSLocation()
        } label: {
          Label("現在地を更新", systemImage: "location")
        }
      } else {
        HStack {
          TextField("市区町村・地点名", text: $query)
            .textInputAutocapitalization(.never)
            .submitLabel(.search)
            .onSubmit(search)
          Button(action: search) {
            if isSearching {
              ProgressView()
            } else {
              Image(systemName: "magnifyingglass")
            }
          }
          .buttonStyle(.bordered)
          .disabled(isSearching || query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
          .accessibilityLabel("地点を検索")
        }

        ForEach(candidates) { candidate in
          Button {
            store.setManualLocation(candidate)
            candidates = []
          } label: {
            VStack(alignment: .leading, spacing: 2) {
              Text(candidate.name)
              if !candidate.detail.isEmpty {
                Text(candidate.detail)
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }
            }
          }
          .buttonStyle(.plain)
        }
      }

      if let location = store.snapshot {
        LabeledContent("使用地点", value: location.name)
        LabeledContent("緯度・経度", value: location.coordinateText)

        Toggle(
          "優先地点",
          isOn: Binding(
            get: { store.snapshot?.isPriority ?? false },
            set: store.setPriority
          )
        )
        Toggle(
          "通知対象",
          isOn: Binding(
            get: { store.snapshot?.notificationsEnabled ?? false },
            set: store.setNotificationsEnabled
          )
        )
        Toggle(
          "一時監視（24時間）",
          isOn: Binding(
            get: { store.snapshot?.isTemporary ?? false },
            set: store.setTemporary
          )
        )
        if let expiresAt = location.expiresAt {
          LabeledContent(
            "監視終了",
            value: expiresAt.formatted(date: .abbreviated, time: .shortened)
          )
        }
        Picker(
          "更新頻度",
          selection: Binding(
            get: { store.snapshot?.updateIntervalMinutes ?? 60 },
            set: store.setUpdateInterval
          )
        ) {
          Text("15分").tag(15)
          Text("30分").tag(30)
          Text("1時間").tag(60)
          Text("3時間").tag(180)
        }
      } else {
        LabeledContent("使用地点", value: "未設定")
      }

      if !store.savedLocations.isEmpty {
        Text("保存済み地点")
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
        ForEach(store.savedLocations) { location in
          HStack(spacing: 10) {
            Button {
              store.selectLocation(id: location.id)
              mode = location.mode
            } label: {
              VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 5) {
                  Text(location.name)
                  if location.isPriority {
                    Image(systemName: "star.fill")
                      .foregroundStyle(.yellow)
                      .accessibilityLabel("優先地点")
                  }
                  if location.isTemporary {
                    Image(systemName: "clock.badge")
                      .foregroundStyle(.orange)
                      .accessibilityLabel("一時監視地点")
                  }
                }
                Text(location.coordinateText)
                  .font(.caption2)
                  .foregroundStyle(.secondary)
              }
              .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            if store.snapshot?.id == location.id {
              Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.blue)
                .accessibilityLabel("選択中")
            }
            Image(systemName: location.notificationsEnabled ? "bell.fill" : "bell.slash")
              .font(.caption)
              .foregroundStyle(location.notificationsEnabled ? .blue : .secondary)
            Button(role: .destructive) {
              store.removeLocation(id: location.id)
            } label: {
              Image(systemName: "trash")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("\(location.name)を削除")
          }
        }
      }

      if let message = searchMessage ?? store.message {
        Text(message)
          .font(.footnote)
          .foregroundStyle(.secondary)
      }
    }
    .onAppear {
      mode = store.snapshot?.mode ?? .gps
    }
  }

  private func search() {
    guard !isSearching else { return }
    isSearching = true
    searchMessage = nil
    Task {
      do {
        let results = try await store.search(query)
        candidates = results
        searchMessage = results.isEmpty ? "候補が見つかりませんでした。" : nil
      } catch {
        candidates = []
        searchMessage = error.localizedDescription
      }
      isSearching = false
    }
  }
}
