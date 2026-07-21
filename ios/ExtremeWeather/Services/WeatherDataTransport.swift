import Foundation

/// Weather model downloads are large enough that a single short connection loss
/// should not force the whole run-candidate search to restart. This transport
/// retries only transient network/server failures and remains immediately
/// cancellable by the owning screen.
enum WeatherDataTransport {
  private static let session: URLSession = {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForRequest = 25
    configuration.timeoutIntervalForResource = 55
    configuration.httpMaximumConnectionsPerHost = 3
    configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
    configuration.waitsForConnectivity = false
    return URLSession(configuration: configuration)
  }()

  static func data(
    for request: URLRequest,
    retryCount: Int = 1
  ) async throws -> (Data, URLResponse) {
    var lastError: Error?

    for attempt in 0...max(retryCount, 0) {
      try Task.checkCancellation()
      do {
        let result = try await session.data(for: request)
        try Task.checkCancellation()
        if attempt < retryCount,
           let response = result.1 as? HTTPURLResponse,
           response.statusCode == 429 || (500...599).contains(response.statusCode) {
          try await retryDelay(after: attempt)
          continue
        }
        return result
      } catch is CancellationError {
        throw CancellationError()
      } catch let error as URLError where error.code == .cancelled {
        throw CancellationError()
      } catch {
        lastError = error
        guard attempt < retryCount, isTransient(error) else { throw error }
        try await retryDelay(after: attempt)
      }
    }

    throw lastError ?? URLError(.unknown)
  }

  private static func retryDelay(after attempt: Int) async throws {
    try await Task.sleep(for: .milliseconds(550 * (attempt + 1)))
  }

  private static func isTransient(_ error: Error) -> Bool {
    guard let error = error as? URLError else { return false }
    switch error.code {
    case .timedOut,
         .networkConnectionLost,
         .cannotConnectToHost,
         .cannotFindHost,
         .dnsLookupFailed:
      return true
    default:
      return false
    }
  }
}
