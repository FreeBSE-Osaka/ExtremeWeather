import SwiftUI

struct HomeView: View {
  @Binding var selectedTab: AppTab
  @AppStorage("appLanguage") private var appLanguageRaw = AppLanguage.japanese.rawValue

  private var usesEnglish: Bool { appLanguageRaw == AppLanguage.english.rawValue }

  var body: some View {
    List {
      Section {
        StatusBanner(usesEnglish: usesEnglish)
      }

      Section(usesEnglish ? "EXTREME-WEATHER DASHBOARD" : "極端気象ダッシュボード") {
        ExtremeWeatherDashboardView(selectedTab: $selectedTab)
          .listRowInsets(EdgeInsets(top: 10, leading: 12, bottom: 10, trailing: 12))
      }

    }
    .navigationTitle(usesEnglish ? "Extreme Weather Overview" : "極端気象概況")
  }
}

private struct StatusBanner: View {
  var usesEnglish: Bool

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(
        usesEnglish ? "Official-source-first Typhoon Monitoring" : "公式情報優先の台風監視",
        systemImage: "checkmark.seal"
      )
        .font(.headline)
      Text(usesEnglish
        ? "Official bulletins, model guidance, satellite structure, and marine risk are shown separately. Unconfirmed signals are never presented as official facts."
        : "公式情報、モデル資料、衛星構造、海況リスクを分けて表示します。公式確認前の情報は強く言い切りません。")
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
    .padding(.vertical, 6)
  }
}

struct StormMonitoringView: View {
  @Environment(\.weatherAPIClient) private var api
  @Binding var selectedTab: AppTab
  @AppStorage("selectedStormID") private var selectedStormID = ""
  @AppStorage("appLanguage") private var appLanguageRaw = AppLanguage.japanese.rawValue
  @State private var monitoringItems: [StormMonitoringItem] = []
  @State private var monitoringTracks: [ForecastTrack] = []
  @State private var storms: [StormSummary] = []
  @State private var phase: LoadingPhase = .loading

  private var usesEnglish: Bool { appLanguageRaw == AppLanguage.english.rawValue }

  var body: some View {
    List {
      Section {
        VStack(alignment: .leading, spacing: 8) {
          Label(
            usesEnglish ? "Typhoon and Tropical Disturbance Monitor" : "台風・熱帯擾乱モニター",
            systemImage: "tropicalstorm"
          )
            .font(.headline)
          Text(usesEnglish
            ? "Current systems are shown from official bulletins and track data. Historical preview storms are never mixed into this live monitor."
            : "公式情報と進路データを中心に表示します。過去のプレビュー台風は現況監視へ混在させません。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
      }

      Section(usesEnglish ? "ACTIVE SYSTEMS" : "監視対象") {
        switch phase {
        case .loading:
          ProgressView()
        case .failed(let message):
          ContentUnavailableView(
            usesEnglish ? "Unable to Load Official Data" : "読み込みできません",
            systemImage: "exclamationmark.triangle",
            description: Text(message)
          )
        case .loaded:
          if monitoringItems.isEmpty {
            ContentUnavailableView(
              usesEnglish ? "No Active Official Systems" : "公式発表中の監視対象はありません",
              systemImage: "checkmark.circle",
              description: Text(usesEnglish
                ? "Pull to refresh. Historical samples are available only in explicitly labeled demos."
                : "下へ引いて更新できます。過去サンプルは明示されたデモでのみ使用します。")
            )
          } else if monitoringItems.contains(where: { $0.summary.latitude != nil && $0.summary.longitude != nil }) {
            StormMonitoringMapView(
              items: monitoringItems,
              tracks: monitoringTracks,
              selectedStormID: $selectedStormID
            )
            .frame(height: 340)
            .listRowInsets(EdgeInsets(top: 8, leading: 12, bottom: 8, trailing: 12))
          }
          ForEach(storms) { storm in
            NavigationLink(value: storm) {
              StormRow(storm: storm, isSelected: selectedStormID == storm.id)
            }
          }
        }
      }
    }
    .navigationTitle(usesEnglish ? "Typhoon Monitoring" : "台風監視")
    .navigationDestination(for: StormSummary.self) { storm in
      StormDetailView(storm: storm, selectedTab: $selectedTab)
    }
    .task { await loadStorms() }
    .refreshable { await loadStorms() }
  }

  private func loadStorms() async {
    phase = .loading
    do {
      async let itemRequest = api.fetchStormMonitoringItems()
      async let trackRequest = api.fetchForecastTracks()
      let loadedItems = try await itemRequest
      let loadedTracks = (try? await trackRequest) ?? []
      guard !Task.isCancelled else { return }
      monitoringItems = loadedItems
      monitoringTracks = loadedTracks
      storms = loadedItems.map(\.summary)
      phase = .loaded
    } catch is CancellationError {
      return
    } catch {
      phase = .failed(error.localizedDescription)
    }
  }
}

struct StormRow: View {
  var storm: StormSummary
  var isSelected: Bool
  @AppStorage("appLanguage") private var appLanguageRaw = AppLanguage.japanese.rawValue

  private var usesEnglish: Bool { appLanguageRaw == AppLanguage.english.rawValue }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        VStack(alignment: .leading, spacing: 4) {
          Text(storm.displayName)
            .font(.headline)
          Text(usesEnglish
            ? "\(storm.basin.uppercased()) · \(storm.officialStatus.internationalTitle)"
            : "\(storm.basinTitle) · \(storm.officialStatus.title)")
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        Spacer()
        if isSelected {
          Image(systemName: "scope")
            .foregroundStyle(.blue)
            .accessibilityLabel(usesEnglish ? "Selected" : "選択中")
        }
        if let pressure = storm.centralPressureHPa {
          Text("\(pressure) hPa")
            .font(.subheadline.weight(.semibold))
        }
      }
      Text(usesEnglish
        ? "Latest monitored system from official agency bulletins."
        : storm.publicHeadline)
        .font(.subheadline)
        .foregroundStyle(.secondary)
      RiskTagStrip(tags: storm.riskTags)
    }
    .padding(.vertical, 6)
  }
}

struct RiskTagStrip: View {
  var tags: [RiskTag]
  @AppStorage("appLanguage") private var appLanguageRaw = AppLanguage.japanese.rawValue

  private var usesEnglish: Bool { appLanguageRaw == AppLanguage.english.rawValue }

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        ForEach(tags, id: \.self) { tag in
          Label(usesEnglish ? tag.englishTitle : tag.title, systemImage: tag.systemImage)
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(.thinMaterial, in: Capsule())
        }
      }
    }
  }
}

enum LoadingPhase: Equatable {
  case loading
  case loaded
  case failed(String)
}

#Preview {
  NavigationStack {
    HomeView(selectedTab: .constant(.home))
      .environment(\.weatherAPIClient, .preview)
  }
}
