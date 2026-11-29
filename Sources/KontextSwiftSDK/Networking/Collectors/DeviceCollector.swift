import KontextKit

/// Adapts KontextKit's String-typed device providers into the typed
/// `DeviceDTO` wire shape, applying enum-with-fallback conversions
/// at the boundary (`hardware.type → HardwareType`,
/// `screen.orientation → ScreenOrientation`, etc.).
///
/// KontextKit lives as a vendored library in three SDKs (sdk-swift,
/// sdk-react-native iOS, sdk-flutter iOS) — the providers themselves
/// are identical across consumers; this collector is sdk-swift's
/// glue between that surface and the strict DTO encoder.
///
/// Uninhabited namespace (`enum`) — purely static API, never instantiated.
@MainActor
enum DeviceCollector {

    /// Returns a `DeviceDTO` with all device info (sync — excludes network).
    static func collect() -> DeviceDTO {
        let hw = HardwareInfoProvider.collect()
        let os = OSInfoProvider.collect()
        let screen = ScreenInfoProvider.collect()
        let power = BatteryInfoProvider.collect()
        let audio = AudioInfoProvider.collect()

        return DeviceDTO(
            hardware: HardwareDTO(
                brand: hw.brand,
                model: hw.model,
                type: HardwareType(rawValue: hw.type) ?? .other,
                bootTime: hw.bootTime
            ),
            os: OSDTO(
                name: os.name,
                version: os.version,
                locale: os.locale,
                timezone: os.timezone
            ),
            screen: ScreenDTO(
                width: screen.width,
                height: screen.height,
                dpr: screen.dpr,
                orientation: ScreenOrientation(rawValue: screen.orientation) ?? .portrait,
                darkMode: screen.darkMode,
                brightness: screen.brightness
            ),
            power: PowerDTO(
                lowPowerMode: power.lowPowerMode,
                batteryState: BatteryState(rawValue: power.batteryState) ?? .unknown,
                batteryLevel: power.batteryLevel
            ),
            audio: AudioDTO(
                volume: audio.volume,
                muted: audio.muted,
                outputPluggedIn: audio.outputPluggedIn,
                outputType: audio.outputType.compactMap { AudioOutputType(rawValue: $0) }
            )
        )
    }

    /// Returns a `DeviceDTO` including async network info. Waits for the
    /// user agent only until `UserAgentLoader.shared`'s deadline; without
    /// it, `network.userAgent` is nil.
    static func collectAsync() async -> DeviceDTO {
        let userAgent = await UserAgentLoader.shared.load()
        // KontextKit 0.1.0 removed on-device network-type and carrier
        // detection (an `NWPathMonitor` read that could double-resume and
        // crash the app), so only the user agent is sent — the ad server
        // doesn't use type or carrier for ad selection.
        let networkDTO = NetworkDTO(type: nil, carrier: nil, userAgent: userAgent)

        let base = collect()
        return DeviceDTO(
            hardware: base.hardware,
            os: base.os,
            screen: base.screen,
            power: base.power,
            audio: base.audio,
            network: networkDTO
        )
    }
}

/// Loads the WebKit user agent with a deadline. It comes from a WKWebView
/// JavaScript evaluation that has no deadline of its own: when WebKit
/// stalls, a caller awaiting it directly never sends its preload.
/// All calls share one evaluation and its one deadline, so a stalled WebKit
/// never gets a second WKWebView and only the calls before the deadline
/// wait; later ones go without a user agent at once. An evaluation that
/// ends without a user agent is retried on the next call.
@MainActor
final class UserAgentLoader {

    static let shared = UserAgentLoader(timeoutNanoseconds: 1_000_000_000) {
        await NetworkInfoProvider.collect().userAgent
    }

    private let timeoutNanoseconds: UInt64
    private let sleep: @Sendable (UInt64) async throws -> Void
    private let source: @MainActor () async -> String?
    private var userAgent: String?
    private var isEvaluating = false
    private var deadlinePassed = false
    /// Tells the running evaluation's deadline from one an earlier
    /// evaluation left behind.
    private var evaluationCount = 0
    private var waiters: [CheckedContinuation<String?, Never>] = []

    init(
        timeoutNanoseconds: UInt64,
        sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) },
        source: @escaping @MainActor () async -> String?
    ) {
        self.timeoutNanoseconds = timeoutNanoseconds
        self.sleep = sleep
        self.source = source
    }

    /// Starts the evaluation unless one is running or the user agent is
    /// known. `/init` calls it so the first preload rarely waits.
    func startLoading() {
        guard userAgent == nil, !isEvaluating else {
            return
        }
        isEvaluating = true
        deadlinePassed = false
        evaluationCount += 1
        let evaluation = evaluationCount
        let timeoutNanoseconds = timeoutNanoseconds
        let sleep = sleep
        let source = source
        // The deadline task is created first, so that its clock starts
        // before the evaluation sets up its WKWebView on the main thread.
        Task { @MainActor [weak self] in
            try? await sleep(timeoutNanoseconds)
            self?.passDeadline(of: evaluation)
        }
        Task { @MainActor [weak self] in
            let userAgent = await source()
            self?.finishEvaluation(with: userAgent)
        }
    }

    /// The user agent, or nil when the evaluation hasn't delivered it by
    /// its deadline.
    func load() async -> String? {
        if let userAgent {
            return userAgent
        }
        startLoading()
        if deadlinePassed {
            return nil
        }
        return await withCheckedContinuation { waiters.append($0) }
    }

    private func passDeadline(of evaluation: Int) {
        guard isEvaluating, evaluation == evaluationCount else {
            return
        }
        deadlinePassed = true
        resumeWaiters(with: nil)
    }

    private func finishEvaluation(with userAgent: String?) {
        isEvaluating = false
        self.userAgent = userAgent
        resumeWaiters(with: userAgent)
    }

    private func resumeWaiters(with userAgent: String?) {
        let waiting = waiters
        waiters = []
        for continuation in waiting {
            continuation.resume(returning: userAgent)
        }
    }
}
