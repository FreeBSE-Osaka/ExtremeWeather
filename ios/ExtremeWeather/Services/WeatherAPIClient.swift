import Foundation
import SwiftUI

struct WeatherAPIClient {
  var fetchStorms: @Sendable () async throws -> [StormSummary]
  var fetchStormMonitoringItems: @Sendable () async throws -> [StormMonitoringItem]
  var fetchStormDetail: @Sendable (StormSummary.ID) async throws -> StormDetail
  var fetchDataSources: @Sendable () async throws -> [WeatherDataSource]
  var fetchForecastTracks: @Sendable () async throws -> [ForecastTrack]
  var fetchForecastTracksForPreset: @Sendable (String) async throws -> [ForecastTrack]

  static let preview = WeatherAPIClient(
    fetchStorms: {
      StormSummary.previewCases
    },
    fetchStormMonitoringItems: {
      StormMonitoringMergeService.merged(jtwc: StormSummary.previewCases, jma: [])
    },
    fetchStormDetail: { id in
      let summary = StormSummary.previewCases.first { $0.id == id } ?? StormSummary.previewCases[0]
      return StormDetail.preview(for: summary)
    },
    fetchDataSources: {
      WeatherDataSource.coreSources
    },
    fetchForecastTracks: {
      ForecastTrack.previewTracks
    },
    fetchForecastTracksForPreset: { presetID in
      ForecastTrack.previewTracks.filter { track in
        guard let preset = ModelGuidancePreset.corePresets.first(where: { $0.id == presetID }) else {
          return true
        }
        return track.matches(preset: preset)
      }
    }
  )

  static let standalone = WeatherAPIClient(
    fetchStorms: {
      await LiveStormMonitoringLoader.load().map(\.summary)
    },
    fetchStormMonitoringItems: {
      await LiveStormMonitoringLoader.load()
    },
    fetchStormDetail: { id in
      let storms = await LiveStormMonitoringLoader.load().map(\.summary)
      let summary = storms.first { $0.id == id } ?? storms.first ?? StormSummary.previewCases[0]
      return StormDetail.live(for: summary)
    },
    fetchDataSources: {
      WeatherDataSource.coreSources
    },
    fetchForecastTracks: {
      do {
        var tracks = try await JTWCClient.live.fetchForecastTracks()
        tracks.append(contentsOf: (try? await JMAClient.live.fetchForecastTracks()) ?? [])
        for remoteURL in ForecastTrackEndpointCatalog.bundleURLs {
          do {
            tracks.append(contentsOf: try await ForecastTrackStore.live.loadRemoteTracks(remoteURL))
          } catch {
            // Keep official tracks visible even if a user-provided model bundle is stale or unavailable.
          }
        }
        if let cachedTracks = try? ForecastTrackStore.live.loadCachedTracks() {
          tracks = ForecastTrackMerge.merged(
            primary: tracks,
            secondary: cachedTracks.filter { !$0.isDirectOfficialTrack && $0.isFresh() }
          )
        }
        try? ForecastTrackStore.live.saveCachedTracks(tracks)
        return tracks
      } catch {
        for remoteURL in ForecastTrackEndpointCatalog.bundleURLs {
          do {
            let tracks = try await ForecastTrackStore.live.loadRemoteTracks(remoteURL)
            try? ForecastTrackStore.live.saveCachedTracks(tracks)
            return tracks
          } catch {
            continue
          }
        }
        if let cachedTracks = try? ForecastTrackStore.live.loadCachedTracks(), !cachedTracks.isEmpty {
          return cachedTracks
        }
        return try ForecastTrackStore.live.loadBundledTracks()
      }
    },
    fetchForecastTracksForPreset: { presetID in
      guard let preset = ModelGuidancePreset.corePresets.first(where: { $0.id == presetID }) else {
        throw ModelTrackFetchError.notConfigured("このモデルの取得プリセットが見つかりません。")
      }
      return try await ForecastModelTrackClient.live.fetchTracks(preset)
    }
  )
}

private enum LiveStormMonitoringLoader {
  static func load() async -> [StormMonitoringItem] {
    let jtwcStorms = (try? await JTWCClient.live.fetchStorms()) ?? []
    let jmaStorms = (try? await JMAClient.live.fetchStorms()) ?? []
    let items = StormMonitoringMergeService.merged(jtwc: jtwcStorms, jma: jmaStorms)
    // Keep the live monitor empty when official sources contain no active
    // system. Preview storms are for SwiftUI previews only and can be stale.
    return items
  }
}

private enum ForecastTrackMerge {
  static func merged(primary: [ForecastTrack], secondary: [ForecastTrack]) -> [ForecastTrack] {
    var seen = Set<String>()
    var out: [ForecastTrack] = []

    for track in primary + secondary {
      if seen.insert(track.id).inserted {
        out.append(track)
      }
    }

    return out
  }
}

enum ModelTrackFetchError: LocalizedError {
  case notConfigured(String)
  case noTracks(String)

  var errorDescription: String? {
    switch self {
    case .notConfigured(let message), .noTracks(let message):
      message
    }
  }
}

private struct WeatherAPIClientKey: EnvironmentKey {
  static let defaultValue = WeatherAPIClient.preview
}

extension EnvironmentValues {
  var weatherAPIClient: WeatherAPIClient {
    get { self[WeatherAPIClientKey.self] }
    set { self[WeatherAPIClientKey.self] = newValue }
  }
}
