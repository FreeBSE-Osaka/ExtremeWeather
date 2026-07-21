import Foundation

struct ForecastModelTrackClient {
  var fetchTracks: @Sendable (ModelGuidancePreset) async throws -> [ForecastTrack]

  static let live = ForecastModelTrackClient(
    fetchTracks: { preset in
      switch preset.id {
      case "jtwc":
        return try await JTWCClient.live.fetchForecastTracks()
      case "jma":
        let tracks = try await JMAClient.live.fetchForecastTracks()
        guard !tracks.isEmpty else {
          throw ModelTrackFetchError.noTracks(preset.missingReason)
        }
        return tracks
      case "gfs", "gefs":
        let bundled = await loadPresetBundles(for: preset)
        if !bundled.isEmpty {
          return bundled
        }
        return try await NCEPModelTrackClient.live.fetchTracks(preset.id)
      default:
        let bundled = await loadPresetBundles(for: preset)
        guard !bundled.isEmpty else {
          throw ModelTrackFetchError.notConfigured(preset.missingReason)
        }
        return bundled
      }
    }
  )

  private static func loadPresetBundles(for preset: ModelGuidancePreset) async -> [ForecastTrack] {
    let endpoints = ForecastTrackEndpointCatalog.endpoints(forPresetID: preset.id)
    guard !endpoints.isEmpty else {
      return []
    }

    var collected: [ForecastTrack] = []
    for endpoint in endpoints {
      do {
        let tracks = try await ForecastTrackStore.live.loadRemoteTracks(endpoint.url)
        let matching = tracks.filter { $0.matches(preset: preset) }
        if !matching.isEmpty {
          collected.append(contentsOf: matching)
        } else if endpoint.id != "manual" && endpoints.count == 1 {
          collected.append(contentsOf: tracks)
        } else {
          continue
        }
      } catch {
        continue
      }
    }

    var seen = Set<String>()
    return collected.filter { track in
      seen.insert(track.id).inserted
    }
  }
}
