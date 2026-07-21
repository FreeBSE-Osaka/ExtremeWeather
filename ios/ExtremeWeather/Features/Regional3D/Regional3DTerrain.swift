import CoreGraphics
import Foundation
import ImageIO

struct Regional3DTerrainGrid: Codable, Sendable {
  static let sourceTitle = "国土地理院 DEM10B"
  static let sourceURL = URL(string: "https://maps.gsi.go.jp/development/demtile.html")!
  // The full map is roughly 6,000 km tall in two RealityKit world units.
  // This keeps terrain readable while avoiding the former 10x+ vertical
  // exaggeration that turned Japan into sharp polygonal pyramids at close
  // range. Regional and local meshes must use exactly the same factor.
  static let worldHeightScale: Float = 0.000_002_2

  let westLongitude: Double
  let eastLongitude: Double
  let southLatitude: Double
  let northLatitude: Double
  let width: Int
  let height: Int
  let elevationsMeters: [Float]
  let revision: String
  let refinements: [Regional3DTerrainGrid]?

  var isValid: Bool {
    width >= 2 && height >= 2 && elevationsMeters.count == width * height
  }

  func contains(latitude: Double, longitude: Double) -> Bool {
    (southLatitude...northLatitude).contains(latitude)
      && (westLongitude...eastLongitude).contains(longitude)
  }

  func elevationMeters(latitude: Double, longitude: Double) -> Float? {
    if let refinements {
      // Refinements are stored from coarse to fine. Prefer the finest grid
      // when multiple Japan detail patches overlap.
      for refinement in refinements.reversed()
        where refinement.contains(latitude: latitude, longitude: longitude) {
        if let elevation = refinement.elevationMeters(latitude: latitude, longitude: longitude) {
          return elevation
        }
      }
    }
    return ownElevationMeters(latitude: latitude, longitude: longitude)
  }

  func ownElevationMeters(latitude: Double, longitude: Double) -> Float? {
    guard isValid, contains(latitude: latitude, longitude: longitude) else { return nil }
    let columnPosition = (longitude - westLongitude) / (eastLongitude - westLongitude)
      * Double(width - 1)
    let rowPosition = (northLatitude - latitude) / (northLatitude - southLatitude)
      * Double(height - 1)
    let left = min(max(Int(floor(columnPosition)), 0), width - 1)
    let right = min(left + 1, width - 1)
    let top = min(max(Int(floor(rowPosition)), 0), height - 1)
    let bottom = min(top + 1, height - 1)
    let horizontal = Float(columnPosition - Double(left))
    let vertical = Float(rowPosition - Double(top))
    let topValue = elevationsMeters[top * width + left]
      + (elevationsMeters[top * width + right] - elevationsMeters[top * width + left]) * horizontal
    let bottomValue = elevationsMeters[bottom * width + left]
      + (elevationsMeters[bottom * width + right] - elevationsMeters[bottom * width + left]) * horizontal
    return topValue + (bottomValue - topValue) * vertical
  }

  func latitude(forRow row: Int) -> Double {
    northLatitude - Double(row) / Double(max(height - 1, 1))
      * (northLatitude - southLatitude)
  }

  func longitude(forColumn column: Int) -> Double {
    westLongitude + Double(column) / Double(max(width - 1, 1))
      * (eastLongitude - westLongitude)
  }

  /// The regional map spans thousands of kilometres, so true-scale relief is
  /// almost flat on a phone. Keep a modest exaggeration for overview use, but
  /// stay far below the former factor that turned real Japanese summits into
  /// needle-like walls in flight mode.
  func worldHeight(latitude: Double, longitude: Double) -> Float {
    guard let meters = elevationMeters(latitude: latitude, longitude: longitude) else { return 0 }
    return min(max(meters, 0), 4_500) * Self.worldHeightScale
  }

  func ownWorldHeight(latitude: Double, longitude: Double) -> Float {
    guard let meters = ownElevationMeters(latitude: latitude, longitude: longitude) else { return 0 }
    return min(max(meters, 0), 4_500) * Self.worldHeightScale
  }

  var refinementGrids: [Regional3DTerrainGrid] {
    refinements ?? []
  }
}

enum Regional3DLocalTerrainDetailLevel: String, Hashable, Sendable {
  case regional
  case close

  var longitudeRadius: Double {
    switch self {
    // RealityKit enters this level from a genuinely high camera. The former
    // 2.8-degree patch covered only one city and exposed the soft overview
    // texture around it. A 12-degree window fills a flight-level view while
    // the close level still supplies street-scale detail on approach.
    case .regional: 6.0
    case .close: 0.55
    }
  }

  var latitudeRadius: Double {
    switch self {
    case .regional: 4.6
    case .close: 0.42
    }
  }

  var quantizationStep: Double {
    switch self {
    case .regional: 1.0
    case .close: 0.125
    }
  }

  var demZoom: Int {
    switch self {
    case .regional: 10
    case .close: 11
    }
  }

  var gridSize: (width: Int, height: Int) {
    switch self {
    case .regional: (289, 257)
    case .close: (257, 225)
    }
  }
}

/// Quantized camera-centred terrain request used only while the user is close
/// to the surface. Keeping the window small avoids replacing the whole western
/// Pacific mesh merely because the camera crossed the overview zoom threshold.
struct Regional3DLocalTerrainRequest: Hashable, Sendable {
  let centerLatitude: Double
  let centerLongitude: Double
  let detailLevel: Regional3DLocalTerrainDetailLevel

  init?(
    latitude: Double,
    longitude: Double,
    detailLevel: Regional3DLocalTerrainDetailLevel = .regional
  ) {
    guard (28.0...47.0).contains(latitude),
          (124.0...148.5).contains(longitude) else {
      return nil
    }
    self.detailLevel = detailLevel
    let step = detailLevel.quantizationStep
    let quantizedLatitude = (latitude / step).rounded() * step
    let quantizedLongitude = (longitude / step).rounded() * step
    centerLatitude = min(
      max(quantizedLatitude, 28.0 + detailLevel.latitudeRadius),
      47.0 - detailLevel.latitudeRadius
    )
    centerLongitude = min(
      max(quantizedLongitude, 124.0 + detailLevel.longitudeRadius),
      148.5 - detailLevel.longitudeRadius
    )
  }

  var westLongitude: Double { centerLongitude - detailLevel.longitudeRadius }
  var eastLongitude: Double { centerLongitude + detailLevel.longitudeRadius }
  var southLatitude: Double { centerLatitude - detailLevel.latitudeRadius }
  var northLatitude: Double { centerLatitude + detailLevel.latitudeRadius }

  var cacheKey: String {
    String(
      format: "local-%@-z%d-lat%+.3f-lon%+.3f-v3",
      detailLevel.rawValue,
      detailLevel.demZoom,
      centerLatitude,
      centerLongitude
    )
    .replacingOccurrences(of: "+", with: "p")
    .replacingOccurrences(of: "-", with: "m")
  }
}

actor Regional3DTerrainStore {
  static let shared = Regional3DTerrainStore()

  enum TerrainError: LocalizedError {
    case insufficientTiles(Int, Int)
    case invalidTile

    var errorDescription: String? {
      switch self {
      case .insufficientTiles(let loaded, let required):
        "国土地理院DEMタイルを十分に取得できませんでした（\(loaded)/\(required)）"
      case .invalidTile:
        "国土地理院DEMタイルを復号できませんでした"
      }
    }
  }

  private struct GridSpecification: Sendable {
    let width: Int
    let height: Int
    let zoom: Int
    let westLongitude: Double
    let eastLongitude: Double
    let southLatitude: Double
    let northLatitude: Double
    let namespace: String

    init(quality: Regional3DRenderQuality) {
      // DEM zoom 7 is roughly kilometre-scale around Japan. It captures the
      // large mountain barriers relevant to regional cloud flow while keeping
      // the first download small enough for a cellular connection.
      zoom = 7
      westLongitude = 124.0
      eastLongitude = 148.5
      southLatitude = 28.0
      northLatitude = 47.0
      namespace = "regional"
      switch quality {
      case .light:
        width = 161
        height = 125
      case .automatic:
        width = 257
        height = 201
      case .detailed:
        width = 385
        height = 301
      }
    }

    private init(
      width: Int,
      height: Int,
      zoom: Int,
      westLongitude: Double,
      eastLongitude: Double,
      southLatitude: Double,
      northLatitude: Double,
      namespace: String
    ) {
      self.width = width
      self.height = height
      self.zoom = zoom
      self.westLongitude = westLongitude
      self.eastLongitude = eastLongitude
      self.southLatitude = southLatitude
      self.northLatitude = northLatitude
      self.namespace = namespace
    }

    static func japanRefinement(quality: Regional3DRenderQuality) -> GridSpecification? {
      guard quality != .light else { return nil }
      // Concentrate the extra samples over Japan instead of multiplying
      // requests across the entire western Pacific. z8 is about twice the
      // source resolution of the regional z7 mesh.
      return GridSpecification(
        width: quality == .detailed ? 337 : 225,
        height: quality == .detailed ? 361 : 241,
        zoom: 8,
        westLongitude: 129.0,
        eastLongitude: 143.5,
        southLatitude: 31.0,
        northLatitude: 46.5,
        namespace: "japan-refined"
      )
    }

    static func japanCloseupRefinement(quality: Regional3DRenderQuality) -> GridSpecification? {
      guard quality == .detailed else { return nil }
      // A z9 patch adds roughly 300–500 m source detail over the mountainous
      // Chubu–Tohoku corridor. It is loaded whenever the normal 3D view is
      // zoomed in or enters flight/cloud mode; it is deliberately independent
      // from the winter-snow diagnostic toggle.
      return GridSpecification(
        width: 225,
        height: 289,
        zoom: 9,
        westLongitude: 136.0,
        eastLongitude: 141.0,
        southLatitude: 35.0,
        northLatitude: 42.5,
        namespace: "japan-closeup"
      )
    }

    static func localDetail(request: Regional3DLocalTerrainRequest) -> GridSpecification {
      // Keep the normal local patch broad enough for flight mode, then switch
      // to a smaller z11 patch only after the camera is genuinely close. The
      // close patch improves both imagery pixels per kilometre and terrain
      // relief while using fewer vertices than the broad z10 patch.
      let size = request.detailLevel.gridSize
      return GridSpecification(
        width: size.width,
        height: size.height,
        zoom: request.detailLevel.demZoom,
        westLongitude: request.westLongitude,
        eastLongitude: request.eastLongitude,
        southLatitude: request.southLatitude,
        northLatitude: request.northLatitude,
        namespace: request.cacheKey
      )
    }

    var cacheKey: String {
      if namespace == "regional" {
        // Preserve the previously shipped regional grid cache.
        return "japan-dem10b-z\(zoom)-\(width)x\(height)-v2"
      }
      return "\(namespace)-dem10b-z\(zoom)-\(width)x\(height)-v1"
    }
  }

  private struct TileKey: Codable, Hashable, Sendable {
    let zoom: Int
    let x: Int
    let y: Int
  }

  private struct TileResult: Sendable {
    let key: TileKey
    let data: Data
    let elevations: [Float]
  }

  private var memoryCache: [String: Regional3DTerrainGrid] = [:]

  func loadJapanTerrain(quality: Regional3DRenderQuality) async throws -> Regional3DTerrainGrid {
    let specification = GridSpecification(quality: quality)
    let base = try await loadGrid(specification: specification)
    guard let refinementSpecification = GridSpecification.japanRefinement(quality: quality),
          let refinement = try? await loadGrid(specification: refinementSpecification) else {
      return base
    }
    var refinements = [refinement]
    if let closeupSpecification = GridSpecification.japanCloseupRefinement(quality: quality),
       let closeup = try? await loadGrid(specification: closeupSpecification) {
      refinements.append(closeup)
    }
    return Regional3DTerrainGrid(
      westLongitude: base.westLongitude,
      eastLongitude: base.eastLongitude,
      southLatitude: base.southLatitude,
      northLatitude: base.northLatitude,
      width: base.width,
      height: base.height,
      elevationsMeters: base.elevationsMeters,
      revision: ([base.revision] + refinements.map(\.revision)).joined(separator: "+"),
      refinements: refinements
    )
  }

  func loadLocalTerrain(
    request: Regional3DLocalTerrainRequest
  ) async throws -> Regional3DTerrainGrid {
    try await loadGrid(specification: .localDetail(request: request))
  }

  private func loadGrid(specification: GridSpecification) async throws -> Regional3DTerrainGrid {
    if let cached = memoryCache[specification.cacheKey] {
      return cached
    }
    if let cached = readGridCache(specification: specification), cached.isValid {
      memoryCache[specification.cacheKey] = cached
      return cached
    }

    let keys = requiredTileKeys(specification: specification)
    var tiles: [TileKey: [Float]] = [:]
    var missing: [TileKey] = []
    for key in keys {
      try Task.checkCancellation()
      if let data = try? Data(contentsOf: tileCacheURL(for: key)) {
        if data.isEmpty {
          // A zero-byte cache entry records GSI's explicit 404 for an
          // ocean-only tile, avoiding the same request on every quality swap.
          tiles[key] = [Float](repeating: 0, count: 256 * 256)
        } else if let elevations = try? Self.decodeElevationTile(data: data) {
          tiles[key] = elevations
        } else {
          missing.append(key)
        }
      } else {
        missing.append(key)
      }
    }

    // Keep request concurrency deliberately bounded. GSI tiles are a public
    // service and the app should not create a burst merely because a detailed
    // mesh contains more vertices.
    for batchStart in stride(from: 0, to: missing.count, by: 4) {
      try Task.checkCancellation()
      let batchEnd = min(batchStart + 4, missing.count)
      let batch = Array(missing[batchStart..<batchEnd])
      let results = await withTaskGroup(of: TileResult?.self, returning: [TileResult].self) { group in
        for key in batch {
          group.addTask {
            guard !Task.isCancelled else { return nil }
            return try? await Self.fetchTile(key: key)
          }
        }
        var values: [TileResult] = []
        for await result in group {
          if let result { values.append(result) }
        }
        return values
      }
      for result in results {
        tiles[result.key] = result.elevations
        saveTile(data: result.data, key: result.key)
      }
    }

    // Explicit ocean-only HTTP 404 responses are inserted into `tiles` as a
    // valid sea-level tile. Entries still absent here are network/decode
    // failures, not ocean. Do not construct a partially missing mesh: it
    // appears as detached triangular terrain when viewed obliquely.
    let minimumTileCount = max(6, Int(ceil(Double(keys.count) * 0.90)))
    guard tiles.count >= minimumTileCount else {
      throw TerrainError.insufficientTiles(tiles.count, keys.count)
    }
    let grid = makeGrid(specification: specification, tiles: tiles)
    guard grid.isValid,
          grid.elevationsMeters.max() ?? 0 > 100 else {
      throw TerrainError.invalidTile
    }
    saveGridCache(grid, specification: specification)
    memoryCache[specification.cacheKey] = grid
    return grid
  }

  private func requiredTileKeys(specification: GridSpecification) -> [TileKey] {
    var keys = Set<TileKey>()
    for row in 0..<specification.height {
      let latitude = specification.northLatitude
        - Double(row) / Double(max(specification.height - 1, 1))
        * (specification.northLatitude - specification.southLatitude)
      for column in 0..<specification.width {
        let longitude = specification.westLongitude
          + Double(column) / Double(max(specification.width - 1, 1))
          * (specification.eastLongitude - specification.westLongitude)
        let sample = Self.tileSample(latitude: latitude, longitude: longitude, zoom: specification.zoom)
        keys.insert(sample.key)
      }
    }
    return keys.sorted {
      if $0.y == $1.y { return $0.x < $1.x }
      return $0.y < $1.y
    }
  }

  private func makeGrid(
    specification: GridSpecification,
    tiles: [TileKey: [Float]]
  ) -> Regional3DTerrainGrid {
    var elevations = [Float](repeating: 0, count: specification.width * specification.height)
    for row in 0..<specification.height {
      let latitude = specification.northLatitude
        - Double(row) / Double(max(specification.height - 1, 1))
        * (specification.northLatitude - specification.southLatitude)
      for column in 0..<specification.width {
        let longitude = specification.westLongitude
          + Double(column) / Double(max(specification.width - 1, 1))
          * (specification.eastLongitude - specification.westLongitude)
        let sample = Self.tileSample(latitude: latitude, longitude: longitude, zoom: specification.zoom)
        guard let tile = tiles[sample.key], tile.count == 256 * 256 else { continue }
        elevations[row * specification.width + column] = tile[sample.pixelY * 256 + sample.pixelX]
      }
    }
    return Regional3DTerrainGrid(
      westLongitude: specification.westLongitude,
      eastLongitude: specification.eastLongitude,
      southLatitude: specification.southLatitude,
      northLatitude: specification.northLatitude,
      width: specification.width,
      height: specification.height,
      elevationsMeters: elevations,
      revision: specification.cacheKey,
      refinements: nil
    )
  }

  private static func tileSample(
    latitude: Double,
    longitude: Double,
    zoom: Int
  ) -> (key: TileKey, pixelX: Int, pixelY: Int) {
    let tileCount = Double(1 << zoom)
    let clampedLatitude = min(max(latitude, -85.051_128_78), 85.051_128_78)
    let radians = clampedLatitude * .pi / 180
    let x = (longitude + 180) / 360 * tileCount
    let y = (1 - log(tan(radians) + 1 / cos(radians)) / .pi) / 2 * tileCount
    let tileX = min(max(Int(floor(x)), 0), Int(tileCount) - 1)
    let tileY = min(max(Int(floor(y)), 0), Int(tileCount) - 1)
    let pixelX = min(max(Int((x - floor(x)) * 256), 0), 255)
    let pixelY = min(max(Int((y - floor(y)) * 256), 0), 255)
    return (TileKey(zoom: zoom, x: tileX, y: tileY), pixelX, pixelY)
  }

  private static func fetchTile(key: TileKey) async throws -> TileResult {
    let url = URL(string: "https://cyberjapandata.gsi.go.jp/xyz/dem_png/\(key.zoom)/\(key.x)/\(key.y).png")!
    var request = URLRequest(url: url)
    request.timeoutInterval = 18
    request.cachePolicy = .reloadIgnoringLocalCacheData
    request.setValue("ExtremeWeather/0.1 (regional terrain)", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: request)
    guard let http = response as? HTTPURLResponse else {
      throw URLError(.badServerResponse)
    }
    if http.statusCode == 404 {
      return TileResult(
        key: key,
        data: Data(),
        elevations: [Float](repeating: 0, count: 256 * 256)
      )
    }
    guard http.statusCode == 200, !data.isEmpty else { throw URLError(.badServerResponse) }
    return TileResult(key: key, data: data, elevations: try decodeElevationTile(data: data))
  }

  private static func decodeElevationTile(data: Data) throws -> [Float] {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
          image.width == 256,
          image.height == 256 else {
      throw TerrainError.invalidTile
    }
    var pixels = [UInt8](repeating: 0, count: 256 * 256 * 4)
    guard let context = CGContext(
      data: &pixels,
      width: 256,
      height: 256,
      bitsPerComponent: 8,
      bytesPerRow: 256 * 4,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        | CGBitmapInfo.byteOrder32Big.rawValue
    ) else {
      throw TerrainError.invalidTile
    }
    context.interpolationQuality = .none
    context.draw(image, in: CGRect(x: 0, y: 0, width: 256, height: 256))

    var elevations = [Float](repeating: 0, count: 256 * 256)
    for index in elevations.indices {
      let offset = index * 4
      let encoded = Int(pixels[offset]) << 16
        | Int(pixels[offset + 1]) << 8
        | Int(pixels[offset + 2])
      let meters: Float
      if encoded == 1 << 23 {
        meters = 0
      } else if encoded < 1 << 23 {
        meters = Float(encoded) * 0.01
      } else {
        meters = Float(encoded - (1 << 24)) * 0.01
      }
      // DEM no-data/corrupt pixels must never become a 4.5 km spike after
      // visual clamping. Japan's source area is safely inside this envelope.
      elevations[index] = meters.isFinite && (-500...5_000).contains(meters)
        ? meters
        : 0
    }
    return elevations
  }

  private func readGridCache(specification: GridSpecification) -> Regional3DTerrainGrid? {
    guard let data = try? Data(contentsOf: gridCacheURL(specification: specification)) else { return nil }
    return try? PropertyListDecoder().decode(Regional3DTerrainGrid.self, from: data)
  }

  private func saveGridCache(
    _ grid: Regional3DTerrainGrid,
    specification: GridSpecification
  ) {
    guard let data = try? PropertyListEncoder().encode(grid) else { return }
    let url = gridCacheURL(specification: specification)
    try? FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try? data.write(to: url, options: [.atomic])
  }

  private func saveTile(data: Data, key: TileKey) {
    let url = tileCacheURL(for: key)
    try? FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(),
      withIntermediateDirectories: true
    )
    try? data.write(to: url, options: [.atomic])
  }

  private func gridCacheURL(specification: GridSpecification) -> URL {
    cacheRoot
      .appendingPathComponent("grids", isDirectory: true)
      // Preserve downloaded source tiles, but rebuild grids accepted by the
      // old 18% completeness rule.
      .appendingPathComponent("\(specification.cacheKey)-complete-v2.plist")
  }

  private func tileCacheURL(for key: TileKey) -> URL {
    cacheRoot
      .appendingPathComponent("tiles", isDirectory: true)
      .appendingPathComponent("z\(key.zoom)-x\(key.x)-y\(key.y).png")
  }

  private var cacheRoot: URL {
    let root = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
      ?? FileManager.default.temporaryDirectory
    return root.appendingPathComponent("Regional3DTerrain/GSI-DEM10B-v1", isDirectory: true)
  }
}
