import AVFoundation

/// Plays an inaudible stream to the current output device.
///
/// macOS streams Bluetooth head-tracking data most reliably while headphones are the
/// active audio route, and routes media button presses to the app that is playing.
/// This keeps both working without any audible sound.
@MainActor
final class AudioKeepAlive {
    private final class ObserverToken: @unchecked Sendable {
        let token: NSObjectProtocol
        init(_ token: NSObjectProtocol) { self.token = token }
        deinit { NotificationCenter.default.removeObserver(token) }
    }

    private let engine = AVAudioEngine()
    private let player = AVAudioPlayerNode()
    private var configured = false
    private var wanted = false
    private var configObserver: ObserverToken?

    private(set) var isRunning = false

    func start() {
        wanted = true
        configureIfNeeded()
        restart()
    }

    func stop() {
        wanted = false
        guard configured else { return }
        player.stop()
        engine.stop()
        isRunning = false
        Diagnostics.log.notice("Audio keep-alive stopped")
    }

    private func configureIfNeeded() {
        guard !configured, let format = Self.format else { return }
        engine.attach(player)
        engine.connect(player, to: engine.mainMixerNode, format: format)
        configured = true

        // Output device changed (e.g. headphones connected) → restart on the new route.
        let token = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.wanted else { return }
                Diagnostics.log.notice("Audio route changed; restarting keep-alive")
                self.isRunning = false
                self.restart()
            }
        }
        configObserver = ObserverToken(token)
    }

    private static let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2)

    private static func silentBuffer() -> AVAudioPCMBuffer? {
        guard let format,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 44_100) else { return nil }
        buffer.frameLength = buffer.frameCapacity
        if let channels = buffer.floatChannelData {
            for c in 0..<Int(format.channelCount) {
                channels[c].update(repeating: 0, count: Int(buffer.frameLength))
            }
        }
        return buffer
    }

    private func restart() {
        guard wanted, let buffer = Self.silentBuffer() else { return }
        do {
            if !engine.isRunning {
                engine.prepare()
                try engine.start()
            }
            if !player.isPlaying {
                player.scheduleBuffer(buffer, at: nil, options: .loops)
                player.play()
            }
            if !isRunning { Diagnostics.log.notice("Audio keep-alive running") }
            isRunning = true
        } catch {
            isRunning = false
            Diagnostics.log.error("Audio keep-alive failed: \(error.localizedDescription, privacy: .public)")
        }
    }
}
