import MapKit
import SwiftUI

struct StormMonitoringMapView: View {
  var items: [StormMonitoringItem]
  var tracks: [ForecastTrack]
  @Binding var selectedStormID: String
  @State private var position: MapCameraPosition = .region(
    MKCoordinateRegion(
      center: CLLocationCoordinate2D(latitude: 20, longitude: 135),
      span: MKCoordinateSpan(latitudeDelta: 42, longitudeDelta: 58)
    )
  )

  private var visibleItems: [StormMonitoringItem] {
    items.filter { $0.summary.latitude != nil && $0.summary.longitude != nil }
  }

  private var selectedItem: StormMonitoringItem? {
    visibleItems.first { $0.matches(selectionID: selectedStormID) }
  }

  private var relevantTracks: [ForecastTrack] {
    tracks.filter { track in
      visibleItems.contains { item in
        track.matches(stormID: item.summary.id)
          || item.sourceIDs.contains(where: { track.matches(stormID: $0) })
      }
    }
  }

  var body: some View {
    Map(position: $position, interactionModes: [.pan, .zoom]) {
      ForEach(relevantTracks) { track in
        if track.coordinates.count >= 2 {
          MapPolyline(coordinates: track.coordinates)
            .stroke(
              track.isDirectOfficialTrack ? Color.black : track.color,
              style: monitoringLineStyle(
                isOfficial: track.isDirectOfficialTrack,
                isSelected: track.matches(stormID: selectedStormID)
              )
            )
        }

        if let coordinate = track.labelCoordinate {
          Annotation(track.guidanceRoleText, coordinate: coordinate) {
            Text("\(track.modelShortCode) · \(track.guidanceRoleText)")
              .font(.caption2.weight(.heavy))
              .foregroundStyle(track.isDirectOfficialTrack ? .primary : track.color)
              .padding(.horizontal, 6)
              .padding(.vertical, 3)
              .background(.regularMaterial, in: Capsule())
              .overlay(
                Capsule()
                  .stroke(track.isDirectOfficialTrack ? .black.opacity(0.55) : track.color.opacity(0.55))
              )
          }
          .annotationTitles(.hidden)
        }
      }

      ForEach(visibleItems) { item in
        if let latitude = item.summary.latitude, let longitude = item.summary.longitude {
          Annotation(
            item.summary.displayName,
            coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
          ) {
            Button {
              selectedStormID = item.summary.id
            } label: {
              StormMonitoringMarker(
                item: item,
                isSelected: item.matches(selectionID: selectedStormID)
              )
            }
            .buttonStyle(.plain)
            .accessibilityLabel(markerAccessibilityLabel(item))
          }
          .annotationTitles(.hidden)
        }
      }
    }
    .mapStyle(.standard(elevation: .flat, pointsOfInterest: .excludingAll))
    .overlay(alignment: .topLeading) {
      mapLegend
        .padding(8)
    }
    .overlay(alignment: .bottom) {
      if let selectedItem {
        selectedCard(selectedItem)
          .padding(8)
      }
    }
    .clipShape(RoundedRectangle(cornerRadius: 14))
    .overlay(
      RoundedRectangle(cornerRadius: 14)
        .stroke(.secondary.opacity(0.18), lineWidth: 0.8)
    )
  }

  private var mapLegend: some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack(spacing: 8) {
        Label("台風", systemImage: "hurricane")
          .foregroundStyle(.red)
        Label("低気圧", systemImage: "tropicalstorm")
          .foregroundStyle(.orange)
        Label("擾乱", systemImage: "scope")
          .foregroundStyle(.purple)
      }
      if !relevantTracks.isEmpty {
        HStack(spacing: 8) {
          Label("公式進路", systemImage: "line.diagonal")
            .foregroundStyle(.primary)
          Label("モデル進路", systemImage: "line.3.horizontal")
            .foregroundStyle(.blue)
        }
      }
    }
    .font(.caption2.weight(.bold))
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
    .background(.ultraThinMaterial, in: Capsule())
  }

  private func selectedCard(_ item: StormMonitoringItem) -> some View {
    VStack(alignment: .leading, spacing: 5) {
      HStack {
        Text(item.summary.displayName)
          .font(.caption.weight(.bold))
        Spacer()
        Text(item.summary.officialStatus.title)
          .font(.caption2.weight(.heavy))
          .foregroundStyle(markerColor(item.summary.officialStatus))
      }
      HStack(spacing: 8) {
        Text(item.sourceNames.joined(separator: " + "))
        if let pressure = item.summary.centralPressureHPa {
          Text("\(pressure) hPa")
        }
        if let wind = item.summary.maximumWindMS {
          Text("最大風速 \(wind) m/s")
        }
      }
      .font(.caption2.weight(.semibold))
      .foregroundStyle(.secondary)

      if let reason = item.mergeReason {
        Label("統合: \(reason)", systemImage: "link")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
    .padding(10)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 11))
  }

  private func markerAccessibilityLabel(_ item: StormMonitoringItem) -> String {
    let pressure = item.summary.centralPressureHPa.map { ", \($0) hPa" } ?? ""
    return "\(item.summary.displayName), \(item.summary.officialStatus.title)\(pressure), \(item.sourceNames.joined(separator: "と"))"
  }

  private func monitoringLineStyle(isOfficial: Bool, isSelected: Bool) -> StrokeStyle {
    if isOfficial {
      return StrokeStyle(
        lineWidth: isSelected ? 5 : 3.5,
        lineCap: .round,
        lineJoin: .round
      )
    }
    return StrokeStyle(
      lineWidth: isSelected ? 4.5 : 3,
      lineCap: .round,
      lineJoin: .round,
      dash: [8, 5]
    )
  }
}

private struct StormMonitoringMarker: View {
  var item: StormMonitoringItem
  var isSelected: Bool

  var body: some View {
    VStack(spacing: 3) {
      ZStack {
        Circle()
          .fill(markerColor(item.summary.officialStatus))
          .frame(width: isSelected ? 38 : 31, height: isSelected ? 38 : 31)
        if item.summary.riskTags.contains(.rapidChange) || item.summary.riskTags.contains(.modelSpread) {
          Circle()
            .stroke(.yellow, lineWidth: 3)
            .frame(width: isSelected ? 45 : 38, height: isSelected ? 45 : 38)
        }
        Image(systemName: markerIcon(item.summary.officialStatus))
          .font(.caption.weight(.heavy))
          .foregroundStyle(.white)
      }
      Text(item.summary.centralPressureHPa.map { "\($0)" } ?? item.summary.officialStatus.title)
        .font(.caption2.weight(.heavy))
        .monospacedDigit()
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(.regularMaterial, in: Capsule())
    }
    .shadow(radius: 3, y: 1)
  }
}

private func markerColor(_ status: OfficialStatus) -> Color {
  switch status {
  case .typhoon: .red
  case .tropicalStorm: .orange
  case .tropicalDepression: .yellow
  case .invest: .purple
  case .watch: .blue
  case .extratropical: .gray
  }
}

private func markerIcon(_ status: OfficialStatus) -> String {
  switch status {
  case .typhoon, .tropicalStorm: "hurricane"
  case .tropicalDepression: "tropicalstorm"
  case .invest, .watch: "scope"
  case .extratropical: "arrow.trianglehead.2.clockwise.rotate.90"
  }
}
