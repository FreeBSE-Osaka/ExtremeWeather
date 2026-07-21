import SwiftUI

struct StormDetailView: View {
  @Environment(\.weatherAPIClient) private var api
  var storm: StormSummary
  @Binding var selectedTab: AppTab
  @AppStorage("selectedStormID") private var selectedStormID = ""

  @State private var detail: StormDetail?
  @State private var phase: LoadingPhase = .loading

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 16) {
        HeaderCard(storm: detail?.summary ?? storm)
        StormQuickActions(storm: detail?.summary ?? storm, selectedTab: $selectedTab, selectedStormID: $selectedStormID)

        switch phase {
        case .loading:
          ProgressView()
            .frame(maxWidth: .infinity)
        case .failed(let message):
          ContentUnavailableView("詳細を読み込めません", systemImage: "exclamationmark.triangle", description: Text(message))
        case .loaded:
          if let detail {
            DetailSection(title: "公式情報", systemImage: "checkmark.shield", text: detail.officialNote)
            DetailSection(title: "モデル資料", systemImage: "point.3.connected.trianglepath.dotted", text: detail.modelNote)
            WatchItems(items: detail.nextWatchItems)
          }
        }
      }
      .padding()
    }
    .navigationTitle(storm.displayName)
    .navigationBarTitleDisplayMode(.inline)
    .onAppear {
      selectedStormID = storm.id
    }
    .task(id: storm.id) {
      await loadDetail()
    }
  }

  private func loadDetail() async {
    phase = .loading
    detail = StormDetail.live(for: storm)
    do {
      let fetchedDetail = try await api.fetchStormDetail(storm.id)
      detail = fetchedDetail.summary.id == storm.id ? fetchedDetail : StormDetail.live(for: storm)
      phase = .loaded
    } catch {
      phase = .loaded
    }
  }
}

private struct HeaderCard: View {
  var storm: StormSummary

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack(alignment: .top) {
        VStack(alignment: .leading, spacing: 4) {
          Text(storm.officialStatus.title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(.secondary)
          Text(storm.displayName)
            .font(.title2.weight(.bold))
        }
        Spacer()
        Image(systemName: "tropicalstorm")
          .font(.title2)
          .foregroundStyle(.blue)
      }

      Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 8) {
        GridRow {
          MetricLabel(title: "位置", value: positionText)
          MetricLabel(title: "中心気圧", value: storm.centralPressureHPa.map { "\($0) hPa" } ?? "--")
        }
        GridRow {
          MetricLabel(title: "最大風速", value: storm.maximumWindMS.map { "\($0) m/s" } ?? "--")
          MetricLabel(title: "移動", value: storm.movement ?? "--")
        }
      }

      RiskTagStrip(tags: storm.riskTags)

      Text("更新: \(storm.updatedAt.formatted(date: .numeric, time: .shortened))")
        .font(.caption2)
        .foregroundStyle(.tertiary)
    }
    .padding()
    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
  }

  private var positionText: String {
    guard let latitude = storm.latitude, let longitude = storm.longitude else {
      return "--"
    }
    return String(format: "%.1fN %.1fE", latitude, longitude)
  }
}

private struct StormQuickActions: View {
  var storm: StormSummary
  @Binding var selectedTab: AppTab
  @Binding var selectedStormID: String

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Label("この台風を確認", systemImage: "arrow.triangle.branch")
        .font(.headline)

      HStack(spacing: 10) {
        Button {
          selectStormAndOpen(.modelMaps)
        } label: {
          Label("進路を見る", systemImage: "map")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.borderedProminent)

        Button {
          selectStormAndOpen(.satellite)
        } label: {
          Label("衛星で見る", systemImage: "cloud.sun")
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.bordered)
      }

      Button {
        selectStormAndOpen(.analysis)
      } label: {
        Label("解析を見る", systemImage: "eye")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.bordered)

      Button {
        selectStormAndOpen(.wind)
      } label: {
        Label("風を見る", systemImage: "wind")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.bordered)

      Button {
        selectStormAndOpen(.alerts)
      } label: {
        Label("通知設定を見る", systemImage: "bell.badge")
          .frame(maxWidth: .infinity)
      }
      .buttonStyle(.bordered)
    }
    .padding()
    .background(.background, in: RoundedRectangle(cornerRadius: 8))
    .overlay {
      RoundedRectangle(cornerRadius: 8)
        .stroke(.quaternary)
    }
  }

  private func selectStormAndOpen(_ tab: AppTab) {
    selectedStormID = storm.id
    selectedTab = tab
  }
}

private struct MetricLabel: View {
  var title: String
  var value: String

  var body: some View {
    VStack(alignment: .leading, spacing: 2) {
      Text(title)
        .font(.caption)
        .foregroundStyle(.secondary)
      Text(value)
        .font(.subheadline.weight(.semibold))
    }
  }
}

private struct DetailSection: View {
  var title: String
  var systemImage: String
  var text: String

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label(title, systemImage: systemImage)
        .font(.headline)
      Text(text)
        .font(.body)
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding()
    .background(.background, in: RoundedRectangle(cornerRadius: 8))
    .overlay {
      RoundedRectangle(cornerRadius: 8)
        .stroke(.quaternary)
    }
  }
}

private struct WatchItems: View {
  var items: [String]

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      Label("次に見るポイント", systemImage: "list.bullet.clipboard")
        .font(.headline)
      ForEach(items, id: \.self) { item in
        Label(item, systemImage: "circle")
          .font(.subheadline)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding()
    .background(.background, in: RoundedRectangle(cornerRadius: 8))
    .overlay {
      RoundedRectangle(cornerRadius: 8)
        .stroke(.quaternary)
    }
  }
}

#Preview {
  NavigationStack {
    StormDetailView(storm: StormSummary.previewCases[0], selectedTab: .constant(.home))
      .environment(\.weatherAPIClient, .preview)
  }
}
