import Foundation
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

    /// Returns a `DeviceDTO` including async network info. Waits at most
    /// `UserAgentLoader.shared`'s timeout for the user agent; without it,
    /// `network.userAgent` is nil.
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
/// Concurrent and later calls share one evaluation, so a stalled WebKit never
/// gets a second WKWebView; an evaluation that ends without a user agent is
/// retried on the next call.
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
    private var waiters: [UUID: CheckedContinuation<String?, Never>] = [:]

    init(
        timeoutNanoseconds: UInt64,
        sleep: @escaping @Sendable (UInt64) async throws -> Void = { try await Task.sleep(nanoseconds: $0) },
        source: @escaping @MainActor () async -> String?
    ) {
        self.timeoutNanoseconds = timeoutNanoseconds
        self.sleep = sleep
        self.source = source
    }

    /// The user agent, or nil when it isn't ready within the timeout.
    func load() async -> String? {
        if let userAgent {
            return userAgent
        }
        startEvaluationIfNeeded()
        let id = UUID()
        let timeoutNanoseconds = timeoutNanoseconds
        let sleep = sleep
        return await withCheckedContinuation { continuation in
            waiters[id] = continuation
            Task { @MainActor [weak self] in
                try? await sleep(timeoutNanoseconds)
                self?.resume(id, with: nil)
            }
        }
    }

    private func startEvaluationIfNeeded() {
        guard !isEvaluating else {
            return
        }
        isEvaluating = true
        let source = source
        Task { @MainActor [weak self] in
            let userAgent = await source()
            guard let self else {
                return
            }
            isEvaluating = false
            self.userAgent = userAgent
            for id in Array(waiters.keys) {
                resume(id, with: userAgent)
            }
        }
    }

    private func resume(_ id: UUID, with userAgent: String?) {
        waiters.removeValue(forKey: id)?.resume(returning: userAgent)
    }
}
