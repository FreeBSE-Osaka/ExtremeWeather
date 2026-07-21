import SwiftUI

struct SatelliteView: View {
  @Environment(\.weatherAPIClient) private var api
  @Environment(\.openURL) private var openURL
  @AppStorage("selectedStormID") private var selectedStormID = ""
  @State private var himawariImage: HimawariImage?
  @State private var himawariPhase: LoadingPhase = .loading
  @State private var selectedHimawariProduct: HimawariProduct = .infrared
  @State private var storms: [StormSummary] = []
  @State private var selectedStorm: SatelliteStormPosition?

  private let products = SatelliteProduct.coreProducts

  var body: some View {
    List {
      Section {
        VStack(alignment: .leading, spacing: 8) {
          Label("衛星・解析プロダクト", systemImage: "cloud.sun")
            .font(.headline)
          Text("アプリ単独で公開ページを開き、雲画像・水蒸気・構造解析を確認します。画像や解析値は各提供元の更新に従います。")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 6)
      }

      Section("ライブ表示") {
        VStack(alignment: .leading, spacing: 10) {
          if let selectedStorm {
            SelectedSatelliteStormCard(marker: selectedStorm)
          } else if !selectedStormID.isEmpty {
            SelectedSatelliteStormPlaceholder(stormID: selectedStormID)
          }

          HStack {
            Label("気象庁 ひまわり", systemImage: "cloud.sun")
              .font(.headline)
              .foregroundStyle(.orange)
            Spacer()
            Button {
              if let url = himawariImage?.imageURL {
                openURL(url)
              }
            } label: {
              Image(systemName: "safari")
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("ひまわり画像を開く")
          }

          Picker("画像種別", selection: $selectedHimawariProduct) {
            ForEach(HimawariProduct.allCases) { product in
              Text(product.title).tag(product)
            }
          }
          .pickerStyle(.segmented)

          HimawariImagePanel(
            image: himawariImage,
            phase: himawariPhase,
            storms: storms,
            selectedStorm: $selectedStorm,
            selectedStormID: $selectedStormID
          )

          if let selectedStorm {
            SatelliteStormInfoPanel(marker: selectedStorm)
          }

          HStack(spacing: 10) {
            Label("赤: 番号付き警報", systemImage: "circle.fill")
              .foregroundStyle(.red)
            Label("黄: Invest", systemImage: "circle.fill")
              .foregroundStyle(.yellow)
          }
          .font(.caption2.weight(.semibold))

          Text(selectedHimawariProduct.note)
            .font(.caption)
            .foregroundStyle(.secondary)
          Text("位置マーカーはJTWC公開テキストからの簡易表示です。詳細位置は公式図で確認してください。")
            .font(.caption2)
            .foregroundStyle(.tertiary)
        }
        .padding(.vertical, 6)
      }

      Section("日本周辺") {
        ForEach(products.filter { $0.group == .japan }) { product in
          SatelliteProductRow(product: product) {
            openURL(product.url)
          }
        }
      }

      Section("熱帯低気圧解析") {
        ForEach(products.filter { $0.group == .tropicalCyclone }) { product in
          SatelliteProductRow(product: product) {
            openURL(product.url)
          }
        }
      }

      Section("使い分け") {
        ProductUseRow(title: "雲のまとまり", value: "ひまわり可視・赤外")
        ProductUseRow(title: "乾燥域と上層流", value: "水蒸気画像")
        ProductUseRow(title: "強度の手掛かり", value: "ADT / 構造解析")
        ProductUseRow(title: "公式位置の確認", value: "JMA / JTWC")
      }
    }
    .navigationTitle("衛星")
    .task(id: selectedHimawariProduct) {
      await loadHimawariImage()
    }
    .task {
      await loadStorms()
    }
    .onChange(of: selectedStormID) {
      syncSelectedStormFromSharedID()
    }
    .refreshable {
      await loadHimawariImage()
      await loadStorms()
    }
  }

  private func loadHimawariImage() async {
    himawariPhase = .loading
    do {
      himawariImage = try await HimawariImageSource.live.fetchLatestImage(selectedHimawariProduct)
      himawariPhase = .loaded
    } catch {
      himawariPhase = .failed(error.localizedDescription)
    }
  }

  private func loadStorms() async {
    storms = (try? await api.fetchStorms()) ?? []
    syncSelectedStormFromSharedID()
  }

  private func syncSelectedStormFromSharedID() {
    guard !selectedStormID.isEmpty else {
      selectedStorm = nil
      return
    }

    if let storm = storms.first(where: { $0.matches(sharedSelectionID: selectedStormID) }),
       let marker = SatelliteStormPosition(storm: storm) {
      selectedStorm = marker
    }
  }
}

private struct HimawariImagePanel: View {
  var image: HimawariImage?
  var phase: LoadingPhase
  var storms: [StormSummary]
  @Binding var selectedStorm: SatelliteStormPosition?
  @Binding var selectedStormID: String

  var body: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 8)
        .fill(.black)
      switch phase {
      case .loading:
        ProgressView()
          .tint(.white)
      case .failed(let message):
        ContentUnavailableView("ひまわり画像を読み込めません", systemImage: "exclamationmark.triangle", description: Text(message))
          .foregroundStyle(.white)
      case .loaded:
        if let image {
          AsyncImage(url: image.imageURL) { phase in
            switch phase {
            case .empty:
              ProgressView()
                .tint(.white)
            case .success(let swiftUIImage):
              ZoomableSatelliteImage(
                image: swiftUIImage,
                storms: storms,
                selectedStorm: $selectedStorm,
                selectedStormID: $selectedStormID
              )
            case .failure:
              ContentUnavailableView("画像を表示できません", systemImage: "photo", description: Text(image.imageURL.absoluteString))
                .foregroundStyle(.white)
            @unknown default:
              EmptyView()
            }
          }
          .overlay(alignment: .bottomTrailing) {
            Text(image.displayTime + " JST")
              .font(.caption2.weight(.semibold))
              .foregroundStyle(.white)
              .padding(.horizontal, 8)
              .padding(.vertical, 5)
              .background(.black.opacity(0.65), in: Capsule())
              .padding(8)
          }
        }
      }
    }
    .frame(height: 430)
    .clipShape(RoundedRectangle(cornerRadius: 8))
  }
}

private struct ZoomableSatelliteImage: View {
  var image: Image
  var storms: [StormSummary]
  @Binding var selectedStorm: SatelliteStormPosition?
  @Binding var selectedStormID: String

  @State private var scale: CGFloat = 1
  @State private var lastScale: CGFloat = 1
  @State private var offset: CGSize = .zero
  @State private var lastOffset: CGSize = .zero

  var body: some View {
    GeometryReader { proxy in
      ZStack {
        image
          .resizable()
          .scaledToFit()
          .frame(width: proxy.size.width, height: proxy.size.height)

        ForEach(stormsWithPosition) { marker in
          if let point = marker.projectedPoint(in: proxy.size) {
            Button {
              selectedStorm = marker
              selectedStormID = marker.id
            } label: {
              SatelliteStormMarker(marker: marker)
                .frame(width: 64, height: 64)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .simultaneousGesture(
              TapGesture().onEnded {
                selectedStorm = marker
                selectedStormID = marker.id
              }
            )
            .position(point)
            .accessibilityLabel("\(marker.name) \(marker.positionText)")
            .accessibilityHint("タップすると衛星画像上の簡易位置情報を表示します。")
            .contextMenu {
              Button("この台風を選択") {
                selectedStorm = marker
                selectedStormID = marker.id
              }
            }
          }
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
        .scaleEffect(scale)
        .offset(offset)
        .background(.black)
        .contentShape(Rectangle())
        .gesture(magnificationGesture.simultaneously(with: dragGesture))
        .onTapGesture(count: 2) {
          reset()
        }
        .overlay(alignment: .topTrailing) {
          HStack(spacing: 8) {
            Menu {
              Button("日本広域") {
                focusJapan(scale: 1.8, latitude: 36.0, longitude: 137.0, in: proxy.size)
              }
              Button("日本拡大") {
                focusJapan(scale: 3.0, latitude: 36.0, longitude: 137.0, in: proxy.size)
              }
              Button("全球") {
                reset()
              }
            } label: {
              Label("日本", systemImage: "map")
            }
            Button {
              zoom(by: 1.35)
            } label: {
              Image(systemName: "plus.magnifyingglass")
            }
            Button {
              zoom(by: 1 / 1.35)
            } label: {
              Image(systemName: "minus.magnifyingglass")
            }
            Button {
              reset()
            } label: {
              Image(systemName: "arrow.counterclockwise")
            }
          }
          .font(.caption.weight(.bold))
          .foregroundStyle(.white)
          .padding(.horizontal, 10)
          .padding(.vertical, 8)
          .background(.black.opacity(0.65), in: Capsule())
          .buttonStyle(.plain)
          .padding(8)
        }
        .overlay(alignment: .bottomLeading) {
          if let selectedStorm {
            SatelliteStormImagePopup(marker: selectedStorm)
              .padding(8)
          }
        }
        .accessibilityElement(children: .contain)
    }
  }

  private var stormsWithPosition: [SatelliteStormPosition] {
    storms.compactMap { storm in
      SatelliteStormPosition(storm: storm)
    }
  }

  private var magnificationGesture: some Gesture {
    MagnificationGesture()
      .onChanged { value in
        scale = clamp(lastScale * value, lower: 1, upper: 6)
        if scale == 1 {
          offset = .zero
          lastOffset = .zero
        }
      }
      .onEnded { _ in
        lastScale = scale
      }
  }

  private var dragGesture: some Gesture {
    DragGesture()
      .onChanged { value in
        guard scale > 1 else {
          offset = .zero
          return
        }
        offset = CGSize(
          width: lastOffset.width + value.translation.width,
          height: lastOffset.height + value.translation.height
        )
      }
      .onEnded { _ in
        lastOffset = offset
      }
  }

  private func reset() {
    withAnimation(.snappy(duration: 0.2)) {
      scale = 1
      lastScale = 1
      offset = .zero
      lastOffset = .zero
    }
  }

  private func zoom(by multiplier: CGFloat) {
    withAnimation(.snappy(duration: 0.18)) {
      scale = clamp(scale * multiplier, lower: 1, upper: 6)
      lastScale = scale
      if scale == 1 {
        offset = .zero
        lastOffset = .zero
      }
    }
  }

  private func focusJapan(scale targetScale: CGFloat, latitude: Double, longitude: Double, in size: CGSize) {
    guard let point = SatelliteStormPosition.projectedPoint(
      latitude: latitude,
      longitude: longitude,
      in: size
    ) else { return }
    let center = CGPoint(x: size.width / 2, y: size.height / 2)
    withAnimation(.snappy(duration: 0.22)) {
      scale = targetScale
      lastScale = targetScale
      offset = CGSize(
        width: -(point.x - center.x) * targetScale,
        height: -(point.y - center.y) * targetScale
      )
      lastOffset = offset
    }
  }

  private func clamp(_ value: CGFloat, lower: CGFloat, upper: CGFloat) -> CGFloat {
    min(max(value, lower), upper)
  }
}

private struct SatelliteStormPosition: Identifiable {
  var id: String
  var name: String
  var status: OfficialStatus
  var latitude: Double
  var longitude: Double
  var pressureHPa: Int?
  var maximumWindMS: Int?
  var movement: String?
  var updatedAt: Date

  var positionText: String {
    String(format: "%.1fN %.1fE", latitude, longitude)
  }

  var updatedText: String {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "ja_JP")
    formatter.timeZone = TimeZone(identifier: "Asia/Tokyo")
    formatter.dateFormat = "M/d HH:mm"
    return formatter.string(from: updatedAt)
  }

  init?(storm: StormSummary) {
    guard let latitude = storm.latitude, let longitude = storm.longitude else {
      return nil
    }
    self.id = storm.id
    self.name = storm.displayName
    self.status = storm.officialStatus
    self.latitude = latitude
    self.longitude = longitude
    self.pressureHPa = storm.centralPressureHPa
    self.maximumWindMS = storm.maximumWindMS
    self.movement = storm.movement
    self.updatedAt = storm.updatedAt
  }

  func projectedPoint(in size: CGSize) -> CGPoint? {
    Self.projectedPoint(latitude: latitude, longitude: longitude, in: size)
  }

  static func projectedPoint(latitude: Double, longitude: Double, in size: CGSize) -> CGPoint? {
    let imageSide = min(size.width, size.height)
    let originX = (size.width - imageSide) / 2
    let originY = (size.height - imageSide) / 2
    let center = CGPoint(x: originX + imageSide / 2, y: originY + imageSide / 2)
    let radius = imageSide * 0.46

    let subSatelliteLongitude = 140.7
    let lat = latitude * .pi / 180
    let dlon = normalizedLongitudeDelta(longitude - subSatelliteLongitude) * .pi / 180
    let visible = cos(lat) * cos(dlon)
    guard visible > 0 else {
      return nil
    }

    return CGPoint(
      x: center.x + radius * CGFloat(cos(lat) * sin(dlon)),
      y: center.y - radius * CGFloat(sin(lat))
    )
  }

  private static func normalizedLongitudeDelta(_ value: Double) -> Double {
    var delta = value
    while delta > 180 { delta -= 360 }
    while delta < -180 { delta += 360 }
    return delta
  }
}

private extension StormSummary {
  func matches(sharedSelectionID: String) -> Bool {
    let normalized = sharedSelectionID
      .lowercased()
      .replacingOccurrences(of: "jtwc-", with: "")
      .replacingOccurrences(of: "jma-", with: "")
    let haystack = "\(id) \(displayName)"
      .lowercased()
      .replacingOccurrences(of: "jtwc-", with: "")
      .replacingOccurrences(of: "jma-", with: "")
    return haystack.contains(normalized)
  }
}

private struct SelectedSatelliteStormCard: View {
  var marker: SatelliteStormPosition

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      HStack(alignment: .top) {
        Label("選択中", systemImage: "scope")
          .font(.caption.weight(.bold))
          .foregroundStyle(.blue)
        Spacer()
        Text(marker.updatedText + " JST")
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      Text(marker.name)
        .font(.headline)
      HStack(spacing: 10) {
        Label(marker.status.title, systemImage: "tropicalstorm")
        Label(marker.positionText, systemImage: "mappin.and.ellipse")
      }
      .font(.caption)
      .foregroundStyle(.secondary)
      HStack(spacing: 10) {
        if let pressure = marker.pressureHPa {
          Label("\(pressure) hPa", systemImage: "gauge.with.dots.needle.bottom.50percent")
        }
        if let wind = marker.maximumWindMS {
          Label("\(wind)m/s", systemImage: "wind")
        }
        if let movement = marker.movement, !movement.isEmpty {
          Label(movement, systemImage: "arrow.up.right")
        }
      }
      .font(.caption2)
      .foregroundStyle(.secondary)
    }
    .padding(10)
    .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    .overlay(
      RoundedRectangle(cornerRadius: 8)
        .stroke(.blue.opacity(0.35), lineWidth: 1)
    )
  }
}

private struct SelectedSatelliteStormPlaceholder: View {
  var stormID: String

  var body: some View {
    Label("進路タブの選択: \(stormID) を照合中", systemImage: "scope")
      .font(.caption.weight(.semibold))
      .foregroundStyle(.secondary)
      .padding(10)
      .frame(maxWidth: .infinity, alignment: .leading)
      .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
  }
}

private struct SatelliteStormInfoPanel: View {
  var marker: SatelliteStormPosition

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack {
        Label(marker.name, systemImage: "location.fill")
          .font(.headline)
        Spacer()
        Text(marker.status.title)
          .font(.caption.weight(.semibold))
          .foregroundStyle(.secondary)
      }
      HStack(spacing: 12) {
        Label(marker.positionText, systemImage: "mappin.and.ellipse")
        if let pressure = marker.pressureHPa {
          Text("\(pressure) hPa")
        } else {
          Text("衛星上の簡易投影位置")
        }
      }
      .font(.caption)
      .foregroundStyle(.secondary)
    }
    .padding(10)
    .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 8))
  }
}

private struct SatelliteStormImagePopup: View {
  var marker: SatelliteStormPosition

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(marker.name)
        .font(.caption.weight(.bold))
      HStack(spacing: 8) {
        Text(marker.status.title)
        Text(marker.positionText)
      }
      .font(.caption2)
    }
    .foregroundStyle(.white)
    .padding(.horizontal, 10)
    .padding(.vertical, 8)
    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 8))
  }
}

private struct SatelliteStormMarker: View {
  var marker: SatelliteStormPosition

  var body: some View {
    VStack(spacing: 3) {
      ZStack {
        Circle()
          .fill(markerColor)
          .frame(width: 14, height: 14)
        Circle()
          .stroke(.white, lineWidth: 2)
          .frame(width: 18, height: 18)
      }
      Text(shortName)
        .font(.caption2.weight(.bold))
        .foregroundStyle(.white)
        .padding(.horizontal, 5)
        .padding(.vertical, 2)
        .background(.black.opacity(0.7), in: Capsule())
    }
    .shadow(color: .black.opacity(0.7), radius: 3)
    .accessibilityLabel("\(marker.name) \(String(format: "%.1f", marker.latitude))N \(String(format: "%.1f", marker.longitude))E")
  }

  private var markerColor: Color {
    switch marker.status {
    case .typhoon, .tropicalStorm: .red
    case .tropicalDepression: .orange
    case .invest, .watch: .yellow
    case .extratropical: .gray
    }
  }

  private var shortName: String {
    if marker.name.contains("09W") { return "09W" }
    if marker.name.contains("96W") { return "96W" }
    return marker.name.split(separator: " ").first.map(String.init) ?? marker.name
  }
}

private struct SatelliteProductRow: View {
  var product: SatelliteProduct
  var action: () -> Void

  var body: some View {
    Button(action: action) {
      HStack(alignment: .top, spacing: 12) {
        Image(systemName: product.systemImage)
          .font(.title3)
          .foregroundStyle(product.tint)
          .frame(width: 28)

        VStack(alignment: .leading, spacing: 4) {
          HStack {
            Text(product.title)
              .font(.headline)
              .foregroundStyle(.primary)
            Spacer()
            Image(systemName: "safari")
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Text(product.description)
            .font(.subheadline)
            .foregroundStyle(.secondary)
          Text(product.url.host() ?? product.url.absoluteString)
            .font(.caption)
            .foregroundStyle(.tertiary)
        }
      }
      .padding(.vertical, 4)
    }
    .buttonStyle(.plain)
  }
}

private struct ProductUseRow: View {
  var title: String
  var value: String

  var body: some View {
    LabeledContent(title, value: value)
      .font(.subheadline)
  }
}

private struct SatelliteProduct: Identifiable {
  enum Group {
    case japan
    case tropicalCyclone
  }

  var id: String
  var title: String
  var description: String
  var url: URL
  var group: Group
  var systemImage: String
  var tint: Color

  static let coreProducts: [SatelliteProduct] = [
    SatelliteProduct(
      id: "jma-himawari",
      title: "気象庁 ひまわり",
      description: "日本周辺の可視・赤外・水蒸気画像を確認します。",
      url: URL(string: "https://www.jma.go.jp/bosai/map.html#contents=himawari")!,
      group: .japan,
      systemImage: "cloud.sun",
      tint: .orange
    ),
    SatelliteProduct(
      id: "jma-typhoon",
      title: "気象庁 台風情報",
      description: "気象庁の台風現況・予報円・強風域を確認します。",
      url: URL(string: "https://www.jma.go.jp/bosai/map.html#contents=typhoon")!,
      group: .japan,
      systemImage: "checkmark.shield",
      tint: .blue
    ),
    SatelliteProduct(
      id: "jtwc",
      title: "JTWC資料",
      description: "警報文、ABPW、TCFAなどの米軍合同台風警報センター資料を確認します。",
      url: URL(string: "https://www.metoc.navy.mil/jtwc/jtwc.html")!,
      group: .tropicalCyclone,
      systemImage: "tropicalstorm",
      tint: .purple
    ),
    SatelliteProduct(
      id: "cimss-tropic",
      title: "CIMSS台風解析",
      description: "ADT、水蒸気、ステアリング、環境場などの構造解析資料を確認します。",
      url: URL(string: "https://tropic.ssec.wisc.edu/")!,
      group: .tropicalCyclone,
      systemImage: "wind",
      tint: .teal
    ),
    SatelliteProduct(
      id: "cimss-wpac-water-vapor",
      title: "CIMSS西太平洋 水蒸気",
      description: "西太平洋の水蒸気・上層環境を確認します。",
      url: URL(string: "https://tropic.ssec.wisc.edu/real-time/windmain.php?&basin=westpac&sat=wgms&prod=wvir&zoom=&time=")!,
      group: .tropicalCyclone,
      systemImage: "humidity",
      tint: .cyan
    )
  ]
}

#Preview {
  NavigationStack {
    SatelliteView()
  }
}
