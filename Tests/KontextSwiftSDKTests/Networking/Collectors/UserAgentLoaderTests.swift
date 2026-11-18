import Foundation
@testable import KontextSwiftSDK
import Testing

@MainActor
struct UserAgentLoaderTests {

    @Test func returnsTheUserAgentWhenItArrivesInTime() async {
        let source = FakeUserAgentSource(answer: .immediately("Mozilla/5.0 (iPhone)"))
        let loader = UserAgentLoader(timeoutNanoseconds: 5_000_000_000, source: source.next)

        #expect(await loader.load() == "Mozilla/5.0 (iPhone)")
    }

    @Test func returnsNilAtTheTimeoutWhenWebKitStalls() async {
        let source = FakeUserAgentSource(answer: .stalled)
        let loader = UserAgentLoader(timeoutNanoseconds: 1_000_000_000, sleep: { _ in }, source: source.next)

        let userAgent = await loader.load()
        source.releaseStalled(with: "late")

        #expect(userAgent == nil)
    }

    @Test func waitsForTheConfiguredTimeout() async {
        let slept = SleepRecorder()
        let source = FakeUserAgentSource(answer: .stalled)
        let loader = UserAgentLoader(
            timeoutNanoseconds: 1_000_000_000,
            sleep: { await slept.record($0) },
            source: source.next
        )

        _ = await loader.load()
        source.releaseStalled(with: "late")

        #expect(await slept.values == [1_000_000_000])
    }

    @Test func concurrentAndLaterCallsShareOneStalledEvaluation() async {
        let source = FakeUserAgentSource(answer: .stalled)
        let loader = UserAgentLoader(timeoutNanoseconds: 50_000_000, source: source.next)

        async let first = loader.load()
        async let second = loader.load()
        _ = await (first, second)
        _ = await loader.load()
        source.releaseStalled(with: "late")

        #expect(source.calls == 1)
    }

    @Test func aStalledEvaluationThatFinishesLateIsUsedByTheNextCall() async {
        let firstTimeout = FirstCallOnly()
        let source = FakeUserAgentSource(answer: .stalled)
        let loader = UserAgentLoader(
            timeoutNanoseconds: 1_000_000_000,
            sleep: { nanoseconds in
                if await !firstTimeout.take() {
                    try await Task.sleep(nanoseconds: nanoseconds * 5)
                }
            },
            source: source.next
        )

        #expect(await loader.load() == nil)
        source.releaseStalled(with: "Mozilla/5.0 (late)")

        #expect(await loader.load() == "Mozilla/5.0 (late)")
        #expect(source.calls == 1)
    }

    @Test func aUserAgentIsEvaluatedOnceAndReused() async {
        let source = FakeUserAgentSource(answer: .immediately("Mozilla/5.0 (iPhone)"))
        let loader = UserAgentLoader(timeoutNanoseconds: 5_000_000_000, source: source.next)

        _ = await loader.load()
        _ = await loader.load()

        #expect(source.calls == 1)
    }

    @Test func anEvaluationWithoutAUserAgentIsRetriedOnTheNextCall() async {
        let source = FakeUserAgentSource(answer: .immediately(nil))
        let loader = UserAgentLoader(timeoutNanoseconds: 5_000_000_000, source: source.next)

        _ = await loader.load()
        _ = await loader.load()

        #expect(source.calls == 2)
    }
}

private actor FirstCallOnly {
    private var taken = false

    func take() -> Bool {
        defer { taken = true }
        return !taken
    }
}

private actor SleepRecorder {
    private(set) var values: [UInt64] = []

    func record(_ nanoseconds: UInt64) {
        values.append(nanoseconds)
    }
}

@MainActor
private final class FakeUserAgentSource {
    enum Answer {
        case immediately(String?)
        case stalled
    }

    private let answer: Answer
    private var waiting: [CheckedContinuation<String?, Never>] = []
    private(set) var calls = 0

    init(answer: Answer) {
        self.answer = answer
    }

    func next() async -> String? {
        calls += 1
        switch answer {
        case .immediately(let userAgent):
            return userAgent
        case .stalled:
            return await withCheckedContinuation { waiting.append($0) }
        }
    }

    func releaseStalled(with userAgent: String?) {
        for continuation in waiting {
            continuation.resume(returning: userAgent)
        }
        waiting = []
    }
}
