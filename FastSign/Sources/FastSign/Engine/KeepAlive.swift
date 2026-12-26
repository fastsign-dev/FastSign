import AVFoundation
import UIKit

/// Keeps FastSign running in the background until the install's done, by playing silence. There's also a background
/// task that gets renewed every 20 s. A phone call stops the silence, so start it again afterwards.
@MainActor
final class KeepAlive {
    private var player: AVAudioPlayer?
    private var task: UIBackgroundTaskIdentifier = .invalid
    private var renew: Timer?
    private var observers: [any NSObjectProtocol] = []
    private(set) var active = false

    func start() {
        guard !active else { return }
        active = true
        play()
        observe()
        beginTask()
        renew = Timer.scheduledTimer(withTimeInterval: 20, repeats: true) { [weak self] _ in
            Task { @MainActor in
                guard let self, self.active else { return }
                self.beginTask()
                // iOS doesn't always say when an interruption is over.
                if self.player?.isPlaying != true { self.play() }
            }
        }
    }

    private func play() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
        try? session.setActive(true)
        guard let silence = try? AVAudioPlayer(data: Self.silentWAV()) else { return }
        silence.numberOfLoops = -1
        silence.volume = 0
        silence.prepareToPlay()
        silence.play()
        player = silence
    }

    private func observe() {
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
                let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt
                guard type == AVAudioSession.InterruptionType.ended.rawValue else { return }
                Task { @MainActor in self?.resume() }
            },
            center.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.resume() }
            },
        ]
    }

    private func resume() {
        guard active else { return }
        play()
        beginTask()
    }

    func stop() {
        guard active else { return }
        active = false
        renew?.invalidate()
        renew = nil
        observers.forEach { NotificationCenter.default.removeObserver($0) }
        observers = []
        player?.stop()
        player = nil
        try? AVAudioSession.sharedInstance().setActive(false, options: [.notifyOthersOnDeactivation])
        if task != .invalid { UIApplication.shared.endBackgroundTask(task) }
        task = .invalid
    }

    private func beginTask() {
        let old = task
        task = UIApplication.shared.beginBackgroundTask(withName: "FastSign install") { [weak self] in
            Task { @MainActor in
                guard let self else { return }
                if self.task != .invalid { UIApplication.shared.endBackgroundTask(self.task); self.task = .invalid }
            }
        }
        if old != .invalid { UIApplication.shared.endBackgroundTask(old) }
    }

    /// 1 s of 8 kHz mono 16-bit silence.
    private static func silentWAV() -> Data {
        let rate: UInt32 = 8000, samples = rate
        let dataLen = samples * 2
        var wav = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { wav.append(contentsOf: $0) } }
        wav.append(contentsOf: Array("RIFF".utf8)); u32(36 + dataLen)
        wav.append(contentsOf: Array("WAVEfmt ".utf8)); u32(16); u16(1); u16(1); u32(rate); u32(rate * 2); u16(2); u16(16)
        wav.append(contentsOf: Array("data".utf8)); u32(dataLen)
        wav.append(Data(count: Int(dataLen)))
        return wav
    }
}
