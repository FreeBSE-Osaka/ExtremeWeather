import AVFoundation
import CoreMotion
import Foundation

@MainActor
final class DeviceObservationManager: ObservableObject {
  @Published private(set) var devicePressureHPa: Double?
  @Published private(set) var relativeAltitudeM: Double?
  @Published private(set) var microphoneLevelDB: Double?
  @Published private(set) var estimatedWindSpeedMS: Double?
  @Published private(set) var pressureAvailable = CMAltimeter.isRelativeAltitudeAvailable()
  @Published private(set) var microphoneAuthorized = false
  @Published private(set) var isMeasuring = false
  @Published private(set) var message: String?

  var windCalibration: Double = 1

  private let altimeter = CMAltimeter()
  private let audioEngine = AVAudioEngine()

  func start() async {
    guard !isMeasuring else { return }
    isMeasuring = true
    startPressure()
    await startMicrophone()
  }

  func stop() {
    altimeter.stopRelativeAltitudeUpdates()
    if audioEngine.isRunning {
      audioEngine.inputNode.removeTap(onBus: 0)
      audioEngine.stop()
      try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
    isMeasuring = false
  }

  private func startPressure() {
    pressureAvailable = CMAltimeter.isRelativeAltitudeAvailable()
    guard pressureAvailable else {
      message = "この端末では気圧計を利用できません。"
      return
    }
    altimeter.startRelativeAltitudeUpdates(to: .main) { [weak self] data, error in
      Task { @MainActor in
        guard let self else { return }
        if let error {
          self.message = error.localizedDescription
          return
        }
        guard let data else { return }
        self.devicePressureHPa = data.pressure.doubleValue * 10
        self.relativeAltitudeM = data.relativeAltitude.doubleValue
      }
    }
  }

  private func startMicrophone() async {
    microphoneAuthorized = await AVCaptureDevice.requestAccess(for: .audio)
    guard microphoneAuthorized else {
      message = "マイクが許可されていないため、風速参考値は取得しません。"
      return
    }

    do {
      let session = AVAudioSession.sharedInstance()
      try session.setCategory(.record, mode: .measurement, options: [.mixWithOthers])
      try session.setActive(true)
      let input = audioEngine.inputNode
      let format = input.inputFormat(forBus: 0)
      input.installTap(onBus: 0, bufferSize: 2_048, format: format) { [weak self] buffer, _ in
        guard let channel = buffer.floatChannelData?[0] else { return }
        let count = Int(buffer.frameLength)
        guard count > 0 else { return }
        var sum: Float = 0
        for index in 0..<count {
          let sample = channel[index]
          sum += sample * sample
        }
        let rms = sqrt(sum / Float(count))
        let decibels = 20 * log10(max(Double(rms), 0.000_001))
        Task { @MainActor in
          guard let self else { return }
          self.microphoneLevelDB = decibels
          // Wind noise varies greatly by case and device. This is deliberately a
          // conservative calibrated reference value, not a physical anemometer.
          let base = max(0, (decibels + 48) * 0.24)
          self.estimatedWindSpeedMS = min(base * self.windCalibration, 45)
        }
      }
      audioEngine.prepare()
      try audioEngine.start()
    } catch {
      message = "マイク観測を開始できませんでした: \(error.localizedDescription)"
    }
  }
}
