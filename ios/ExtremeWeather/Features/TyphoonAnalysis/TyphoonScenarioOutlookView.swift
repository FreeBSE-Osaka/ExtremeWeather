import SwiftUI

struct TyphoonScenarioOutlookView: View {
  var input: TyphoonScenarioInput
  @State private var outlook: TyphoonScenarioOutlook?

  var body: some View {
    Group {
      if let outlook {
        VStack(alignment: .leading, spacing: 12) {
          statusHeader(outlook)
          horizonRow(outlook.horizons)

          VStack(alignment: .leading, spacing: 8) {
            Text("条件別シナリオ")
              .font(.subheadline.weight(.bold))
            ForEach(outlook.scenarios) { scenario in
              scenarioRow(scenario)
            }
          }

          DisclosureGroup("発達要因表") {
            VStack(spacing: 7) {
              ForEach(outlook.environmentFactors) { factor in
                environmentFactorRow(factor)
              }
            }
            .padding(.top, 6)
          }
          .font(.caption.weight(.semibold))

          VStack(alignment: .leading, spacing: 5) {
            Text("予報整合・急発達")
              .font(.subheadline.weight(.bold))
            Text("モデル一致度: \(outlook.modelAgreement)")
            Text("前回ランとの差: \(outlook.previousRunChange)")
            Text("急発達条件: \(outlook.rapidIntensification)")
          }
          .font(.caption)

          VStack(alignment: .leading, spacing: 5) {
            Text("構造スナップショット")
              .font(.subheadline.weight(.bold))
            ForEach(outlook.structureSummary, id: \.self) { item in
              Text(item)
                .font(.caption)
            }
          }

          HStack(spacing: 8) {
            ForEach(outlook.historyChanges) { change in
              VStack(spacing: 3) {
                Text("\(change.hours)時間")
                  .font(.caption2.weight(.bold))
                Text(change.summary)
                  .font(.caption2)
                  .multilineTextAlignment(.center)
                  .foregroundStyle(change.hasComparison ? .primary : .secondary)
              }
              .frame(maxWidth: .infinity)
            }
          }

          DisclosureGroup("採用した根拠") {
            VStack(alignment: .leading, spacing: 4) {
              ForEach(outlook.basis, id: \.self) { basis in
                Text("• \(basis)")
              }
              Text("これはアプリ独自評価です。公式情報やモデル予報と同一ではありません。")
                .fontWeight(.semibold)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.top, 5)
          }
          .font(.caption.weight(.semibold))
        }
        .padding(.vertical, 4)
      } else {
        ProgressView()
          .frame(maxWidth: .infinity)
      }
    }
    .task(id: input.signature) {
      outlook = TyphoonScenarioOutlookService.assessAndRecord(input)
    }
  }

  private func statusHeader(_ outlook: TyphoonScenarioOutlook) -> some View {
    HStack(alignment: .top) {
      VStack(alignment: .leading, spacing: 3) {
        Label("アプリ独自評価", systemImage: "app.badge")
          .font(.caption.weight(.bold))
          .foregroundStyle(.secondary)
        Text(outlook.dataStatus)
          .font(.headline)
          .foregroundStyle(outlook.dataStatus.contains("保留") ? .orange : .primary)
      }
      Spacer()
      Text("確信度 \(outlook.confidence.title)")
        .font(.caption.weight(.heavy))
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(.secondary.opacity(0.12), in: Capsule())
    }
  }

  private func horizonRow(_ horizons: [TyphoonHorizonOutlook]) -> some View {
    HStack(spacing: 8) {
      ForEach(horizons) { horizon in
        VStack(spacing: 3) {
          Text("+\(horizon.hours)h")
            .font(.caption.weight(.heavy))
          Text(horizon.tendency)
            .font(.caption.weight(.semibold))
          Text(horizon.note)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
        }
        .padding(7)
        .frame(maxWidth: .infinity, minHeight: 78)
        .background(.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 9))
      }
    }
  }

  private func scenarioRow(_ scenario: TyphoonIntensityScenario) -> some View {
    HStack(alignment: .top, spacing: 9) {
      Image(systemName: scenario.kind.systemImage)
        .frame(width: 20)
      VStack(alignment: .leading, spacing: 2) {
        Text(scenario.kind.title)
          .font(.caption.weight(.bold))
        Text(scenario.condition)
          .font(.caption2)
          .foregroundStyle(.secondary)
        Text(scenario.support)
          .font(.caption2.weight(.semibold))
      }
    }
  }

  private func environmentFactorRow(
    _ factor: TyphoonEnvironmentFactorAssessment
  ) -> some View {
    HStack(alignment: .top, spacing: 8) {
      VStack(alignment: .leading, spacing: 2) {
        Text(factor.title)
          .fontWeight(.semibold)
        Text(factor.detail)
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
      Spacer(minLength: 8)
      VStack(alignment: .trailing, spacing: 2) {
        Text(factor.status)
          .foregroundStyle(factor.hasData ? Color.primary : Color.orange)
        Text(factor.trend)
          .font(.caption2)
          .foregroundStyle(.secondary)
      }
    }
  }
}
