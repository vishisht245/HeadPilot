import Darwin
import Foundation
import HeadPilotCore

/// Streams head attitude from Sony WF/WH-1000XM5, ULT WEAR, LinkBuds, Pixel Buds Pro,
/// and other Android Head Tracker HID headsets via the bundled `sony-head-tracker-macos` bridge.
final class SonyHeadphoneMotionService: @unchecked Sendable {
    var onSample: (@MainActor @Sendable (MotionSample) -> Void)?
    var onConnectionChange: (@MainActor @Sendable (Bool) -> Void)?
    var onError: (@MainActor @Sendable (Error) -> Void)?

    private let requestedPort: UInt16
    private let stateLock = NSLock()
    private let processQueue = DispatchQueue(label: "io.github.vishisht245.HeadPilot.SonyBridgeProcess", qos: .utility)

    private var _isActive = false
    private var _isStreaming = false
    private var _bridgeRunning = false
    private var boundPort: UInt16 = 0
    private var socketFd: Int32 = -1
    private var listenThread: Thread?
    private var trackerProcess: Process?
    private var logFileHandle: FileHandle?
    private var restartWorkItem: DispatchWorkItem?
    private var lastSampleTime: TimeInterval = 0
    private var stopRequested = false
    private var sessionID: UInt64 = 0

    var isActive: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isActive
    }

    var isStreaming: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _isStreaming
    }

    var bridgeRunning: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return _bridgeRunning && (trackerProcess?.isRunning == true)
    }

    private static let fallbackPort: UInt16 = 4242
    private static let maxLogBytes: off_t = 2 * 1024 * 1024

    /// `port == 0` binds an exclusive ephemeral localhost port when spawning the bundled bridge,
    /// or binds `4242` when waiting for an external bridge.
    init(port: UInt16 = 0) {
        self.requestedPort = port
    }

    deinit {
        stop(waitForExit: false)
    }

    static var bundledBinaryPath: String? {
        let candidates = [
            Bundle.main.path(forResource: "sony-head-tracker-macos", ofType: nil),
            Bundle.main.bundlePath + "/Contents/Resources/sony-head-tracker-macos",
            Bundle.main.bundlePath + "/Contents/MacOS/sony-head-tracker-macos",
            FileManager.default.currentDirectoryPath + "/bin/sony-head-tracker-macos",
        ].compactMap { $0 }
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    var isAvailable: Bool { Self.bundledBinaryPath != nil }

    func start() {
        stateLock.lock()
        guard !_isActive else {
            stateLock.unlock()
            return
        }
        _isActive = true
        stopRequested = false
        restartWorkItem?.cancel()
        restartWorkItem = nil
        sessionID &+= 1
        let currentSession = sessionID
        stateLock.unlock()

        // Bind UDP before launching the bridge so an exclusive ephemeral port is assigned first.
        guard let activePort = startUdpListener(sessionID: currentSession) else { return }
        startTrackerProcess(port: activePort, sessionID: currentSession)
    }

    func stop(waitForExit: Bool = false) {
        stateLock.lock()
        let wasActive = _isActive
        let fd = socketFd
        let proc = trackerProcess
        let thread = listenThread
        let handle = logFileHandle
        let wasStreaming = _isStreaming
        restartWorkItem?.cancel()
        restartWorkItem = nil
        guard wasActive || fd >= 0 || proc != nil || thread != nil || handle != nil else {
            stateLock.unlock()
            return
        }
        _isActive = false
        stopRequested = true
        sessionID &+= 1
        socketFd = -1
        trackerProcess = nil
        listenThread = nil
        logFileHandle = nil
        boundPort = 0
        _isStreaming = false
        _bridgeRunning = false
        stateLock.unlock()

        if fd >= 0 {
            Darwin.shutdown(fd, SHUT_RDWR)
            close(fd)
        }
        thread?.cancel()

        if let proc, proc.isRunning {
            proc.terminate()
        }

        struct CleanupHandles: @unchecked Sendable {
            let proc: Process?
            let handle: FileHandle?
        }
        let handles = CleanupHandles(proc: proc, handle: handle)

        let finishCleanup: @Sendable () -> Void = {
            if let p = handles.proc, p.isRunning {
                let deadline = Date().addingTimeInterval(0.3)
                while p.isRunning && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                if p.isRunning {
                    kill(p.processIdentifier, SIGKILL)
                }
            }
            try? handles.handle?.close()
        }

        if waitForExit {
            processQueue.sync(execute: finishCleanup)
        } else {
            processQueue.async(execute: finishCleanup)
        }

        if wasStreaming {
            Task { @MainActor [weak self] in
                self?.onConnectionChange?(false)
            }
        }
    }

    func restart() {
        stop(waitForExit: false)
        let work = DispatchWorkItem { [weak self] in
            self?.start()
        }
        stateLock.lock()
        restartWorkItem?.cancel()
        restartWorkItem = work
        stateLock.unlock()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
    }

    func recenter() {
        stateLock.lock()
        let proc = trackerProcess
        stateLock.unlock()
        if let proc, proc.isRunning {
            kill(proc.processIdentifier, SIGUSR1)
        }
    }

    // MARK: - Process Management

    private func startTrackerProcess(port: UInt16, sessionID expectedSession: UInt64) {
        guard let binaryPath = Self.bundledBinaryPath else {
            Diagnostics.log.notice("Android HID bridge binary not found; waiting on UDP port \(port, privacy: .public)")
            return
        }

        processQueue.async { [weak self] in
            guard let self else { return }
            self.stateLock.lock()
            let stillValid = self._isActive && !self.stopRequested && self.sessionID == expectedSession
            let alreadyRunning = self.trackerProcess?.isRunning == true
            self.stateLock.unlock()
            guard stillValid, !alreadyRunning else { return }

            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: binaryPath)
            proc.arguments = ["bridge", "--port", "\(port)"]

            let handle = Self.openPrivateLogHandle()
            if let handle {
                proc.standardOutput = handle
                proc.standardError = handle
            } else {
                proc.standardOutput = FileHandle.nullDevice
                proc.standardError = FileHandle.nullDevice
            }

            proc.terminationHandler = { [weak self] terminated in
                guard let self else { return }
                Diagnostics.log.notice("Android HID bridge exited with code \(terminated.terminationStatus, privacy: .public)")

                self.stateLock.lock()
                let exitedCurrent = self.trackerProcess === terminated
                if exitedCurrent {
                    self.trackerProcess = nil
                    self._bridgeRunning = false
                    try? self.logFileHandle?.close()
                    self.logFileHandle = nil
                }
                let canSchedule = exitedCurrent && self._isActive && !self.stopRequested && self.sessionID == expectedSession
                var restartWork: DispatchWorkItem?
                if canSchedule {
                    let work = DispatchWorkItem { [weak self] in
                        guard let self else { return }
                        self.stateLock.lock()
                        let shouldRestart = self._isActive && !self.stopRequested && self.sessionID == expectedSession && self.trackerProcess == nil
                        let restartPort = self.boundPort
                        self.stateLock.unlock()
                        if shouldRestart, restartPort > 0 {
                            self.startTrackerProcess(port: restartPort, sessionID: expectedSession)
                        }
                    }
                    self.restartWorkItem?.cancel()
                    self.restartWorkItem = work
                    restartWork = work
                }
                self.stateLock.unlock()

                if let restartWork {
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + 2.0, execute: restartWork)
                }
            }

            do {
                try proc.run()
                self.stateLock.lock()
                let cancelledDuringLaunch = !self._isActive || self.stopRequested || self.sessionID != expectedSession
                if cancelledDuringLaunch {
                    self.stateLock.unlock()
                    if proc.isRunning { proc.terminate() }
                    try? handle?.close()
                    return
                }
                self.trackerProcess = proc
                self.logFileHandle = handle
                self._bridgeRunning = true
                self.stateLock.unlock()
                Diagnostics.log.notice("Android HID bridge launched (PID: \(proc.processIdentifier, privacy: .public), port: \(port, privacy: .public))")
            } catch {
                try? handle?.close()
                Diagnostics.log.error("Failed to launch Android HID bridge: \(error.localizedDescription, privacy: .public)")
                Task { @MainActor [weak self] in
                    self?.onError?(error)
                }
            }
        }
    }

    /// Opens a private append-only log inside `~/Library/Logs/HeadPilot/` without following symlinks.
    private static func openPrivateLogHandle() -> FileHandle? {
        guard let library = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first else {
            return nil
        }
        let logDir = library.appendingPathComponent("Logs/HeadPilot", isDirectory: true)
        do {
            try FileManager.default.createDirectory(
                at: logDir,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return nil
        }

        let logPath = logDir.appendingPathComponent("sony-head-tracker.log").path
        var st = stat()
        var flags = O_CREAT | O_WRONLY | O_APPEND | O_NOFOLLOW
        if lstat(logPath, &st) == 0 {
            if (st.st_mode & S_IFMT) == S_IFLNK {
                Diagnostics.log.error("Refusing symlink at bridge log path")
                return nil
            }
            if st.st_size > maxLogBytes {
                flags = O_CREAT | O_WRONLY | O_TRUNC | O_NOFOLLOW
            }
        }
        let fd = Darwin.open(logPath, flags, 0o600)
        guard fd >= 0 else { return nil }
        return FileHandle(fileDescriptor: fd, closeOnDealloc: true)
    }

    // MARK: - UDP Listener

    private func startUdpListener(sessionID expectedSession: UInt64) -> UInt16? {
        let fd = socket(AF_INET, SOCK_DGRAM, 0)
        guard fd >= 0 else {
            Diagnostics.log.error("SonyMotion socket creation failed: \(errno, privacy: .public)")
            return nil
        }

        // 500ms timeout so listener thread wakes cleanly to detect stalls and cancellation.
        var tv = timeval(tv_sec: 0, tv_usec: 500_000)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))

        let bindPort: UInt16 = requestedPort != 0
            ? requestedPort
            : (Self.bundledBinaryPath != nil ? 0 : Self.fallbackPort)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = in_port_t(bindPort).bigEndian
        addr.sin_addr.s_addr = inet_addr("127.0.0.1")

        let bindResult = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }

        guard bindResult == 0 else {
            Diagnostics.log.error("SonyMotion UDP bind failed on port \(bindPort, privacy: .public): \(errno, privacy: .public)")
            close(fd)
            return nil
        }

        var boundAddr = sockaddr_in()
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        let nameResult = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &len)
            }
        }
        guard nameResult == 0 else {
            Diagnostics.log.error("SonyMotion getsockname failed: \(errno, privacy: .public)")
            close(fd)
            return nil
        }
        let actualPort = UInt16(bigEndian: boundAddr.sin_port)

        let thread = Thread { [weak self] in
            self?.runListenLoop(expectedSession: expectedSession)
        }
        thread.name = "io.github.vishisht245.HeadPilot.SonyMotionListener"
        thread.qualityOfService = .userInteractive

        stateLock.lock()
        guard _isActive, !stopRequested, sessionID == expectedSession else {
            stateLock.unlock()
            close(fd)
            return nil
        }
        socketFd = fd
        boundPort = actualPort
        listenThread = thread
        stateLock.unlock()

        thread.start()
        return actualPort
    }

    private func runListenLoop(expectedSession: UInt64) {
        var buffer = [UInt8](repeating: 0, count: 512)
        var connectedReported = false

        while !Thread.current.isCancelled {
            stateLock.lock()
            let active = _isActive && !stopRequested && sessionID == expectedSession
            let fd = socketFd
            stateLock.unlock()
            guard active, fd >= 0 else { break }

            let bytesRead = recv(fd, &buffer, buffer.count, 0)
            if bytesRead >= OpenTrackPacket.minimumByteCount {
                let now = ProcessInfo.processInfo.systemUptime
                let sample = buffer.withUnsafeBytes { raw -> MotionSample? in
                    let slice = UnsafeRawBufferPointer(rebasing: raw.prefix(Int(bytesRead)))
                    return OpenTrackPacket.decode(slice, timestamp: now)
                }
                guard let sample else { continue }
                lastSampleTime = now

                if !connectedReported {
                    connectedReported = true
                    stateLock.lock()
                    _isStreaming = true
                    stateLock.unlock()
                    Task { @MainActor [weak self] in
                        self?.onConnectionChange?(true)
                    }
                }

                Task { @MainActor [weak self] in
                    self?.onSample?(sample)
                }
            } else if bytesRead < 0 {
                let err = errno
                if err == EAGAIN || err == EWOULDBLOCK || err == EINTR {
                    let now = ProcessInfo.processInfo.systemUptime
                    if connectedReported, now - lastSampleTime > 2.0 {
                        connectedReported = false
                        stateLock.lock()
                        _isStreaming = false
                        stateLock.unlock()
                        Task { @MainActor [weak self] in
                            self?.onConnectionChange?(false)
                        }
                    }
                    continue
                } else {
                    stateLock.lock()
                    let expectedStop = stopRequested || !_isActive
                    stateLock.unlock()
                    if !expectedStop {
                        Diagnostics.log.error("SonyMotion recv error: \(err, privacy: .public)")
                    }
                    break
                }
            }
        }
    }
}
