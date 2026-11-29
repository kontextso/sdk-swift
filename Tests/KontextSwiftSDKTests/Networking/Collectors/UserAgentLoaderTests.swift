@testable import KontextSwiftSDK
import Testing

/// The deadline is passed by the test (`FakeDeadlines`), not by the clock,
/// so no test depends on how fast the runner is.
@MainActor
struct UserAgentLoaderTests {

    private func makeLoader(source: FakeUserAgentSource, deadlines: FakeDeadlines) -> UserAgentLoader {
        UserAgentLoader(timeoutNanoseconds: 1_000_000_000, sleep: { await deadlines.wait($0) }, source: source.next)
    }

    /// Starts a call and records what it returns, so a test can see
    /// whether the call has returned yet.
    private func startCall(_ loader: UserAgentLoader, into results: TestCollector<String?>) {
        Task { results.append(await loader.load()) }
    }

    @Test func returnsTheUserAgentWhenItArrivesBeforeTheDeadline() async {
        let source = FakeUserAgentSource(.immediately("Mozilla/5.0 (iPhone)"))
        let deadlines = FakeDeadlines()
        let loader = makeLoader(source: source, deadlines: deadlines)

        #expect(await loader.load() == "Mozilla/5.0 (iPhone)")

        deadlines.passAll()
    }

    @Test func waitsUntilTheDeadlineWhenWebKitStalls() async throws {
        let source = FakeUserAgentSource(.stalled)
        let deadlines = FakeDeadlines()
        let loader = makeLoader(source: source, deadlines: deadlines)
        let results = TestCollector<String?>()

        startCall(loader, into: results)
        try #require(await waitFor { deadlines.count == 1 })
        #expect(deadlines.durations == [1_000_000_000])
        #expect(results.isEmpty)

        deadlines.pass(0)
        try #require(await waitFor { results.count == 1 })
        #expect(results.values == [nil])

        source.releaseStalled(with: nil)
    }

    @Test func callsBeforeTheDeadlineShareOneEvaluationAndOneDeadline() async throws {
        let source = FakeUserAgentSource(.stalled)
        let deadlines = FakeDeadlines()
        let loader = makeLoader(source: source, deadlines: deadlines)
        let results = TestCollector<String?>()

        startCall(loader, into: results)
        startCall(loader, into: results)
        startCall(loader, into: results)
        try #require(await waitFor { deadlines.count == 1 })
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(results.isEmpty)

        deadlines.pass(0)
        try #require(await waitFor { results.count == 3 })

        #expect(results.values == [nil, nil, nil])
        #expect(source.calls == 1)
        #expect(deadlines.count == 1)

        source.releaseStalled(with: nil)
    }

    @Test func aCallAfterTheDeadlineDoesNotWaitWhileWebKitStillStalls() async throws {
        let source = FakeUserAgentSource(.stalled)
        let deadlines = FakeDeadlines()
        let loader = makeLoader(source: source, deadlines: deadlines)
        let results = TestCollector<String?>()

        startCall(loader, into: results)
        try #require(await waitFor { deadlines.count == 1 })
        deadlines.pass(0)
        try #require(await waitFor { results.count == 1 })

        startCall(loader, into: results)
        try #require(await waitFor { results.count == 2 })

        #expect(results.values == [nil, nil])
        #expect(source.calls == 1)
        #expect(deadlines.count == 1)

        deadlines.passAll()
        source.releaseStalled(with: nil)
    }

    @Test func aUserAgentThatArrivesAfterTheDeadlineIsUsedByLaterCalls() async throws {
        let source = FakeUserAgentSource(.stalled)
        let deadlines = FakeDeadlines()
        let loader = makeLoader(source: source, deadlines: deadlines)
        let results = TestCollector<String?>()

        startCall(loader, into: results)
        try #require(await waitFor { deadlines.count == 1 })
        deadlines.pass(0)
        try #require(await waitFor { results.count == 1 })
        #expect(results.values == [nil])

        source.releaseStalled(with: "Mozilla/5.0 (late)")
        try #require(await waitFor { source.finished == 1 })

        #expect(await loader.load() == "Mozilla/5.0 (late)")
        #expect(source.calls == 1)
        #expect(deadlines.count == 1)
    }

    @Test func aUserAgentIsEvaluatedOnceAndReused() async {
        let source = FakeUserAgentSource(.immediately("Mozilla/5.0 (iPhone)"))
        let deadlines = FakeDeadlines()
        let loader = makeLoader(source: source, deadlines: deadlines)

        #expect(await loader.load() == "Mozilla/5.0 (iPhone)")
        #expect(await loader.load() == "Mozilla/5.0 (iPhone)")
        #expect(source.calls == 1)

        deadlines.passAll()
    }

    @Test func anEvaluationWithoutAUserAgentIsRetriedOnTheNextCall() async {
        let source = FakeUserAgentSource(.immediately(nil), .immediately("Mozilla/5.0 (iPhone)"))
        let deadlines = FakeDeadlines()
        let loader = makeLoader(source: source, deadlines: deadlines)

        #expect(await loader.load() == nil)
        #expect(await loader.load() == "Mozilla/5.0 (iPhone)")
        #expect(source.calls == 2)

        deadlines.passAll()
    }

    @Test func aDeadlineLeftByAnEarlierEvaluationDoesNotEndTheNextOne() async throws {
        let source = FakeUserAgentSource(.immediately(nil), .stalled)
        let deadlines = FakeDeadlines()
        let loader = makeLoader(source: source, deadlines: deadlines)
        let results = TestCollector<String?>()

        #expect(await loader.load() == nil)
        try #require(await waitFor { deadlines.count == 1 })
        startCall(loader, into: results)
        try #require(await waitFor { deadlines.count == 2 })

        deadlines.pass(0)
        try? await Task.sleep(nanoseconds: 50_000_000)
        #expect(results.isEmpty)

        deadlines.pass(1)
        try #require(await waitFor { results.count == 1 })
        #expect(results.values == [nil])

        source.releaseStalled(with: nil)
    }

    @Test func startLoadingEvaluatesAheadSoTheFirstCallDoesNotWait() async throws {
        let source = FakeUserAgentSource(.immediately("Mozilla/5.0 (iPhone)"))
        let deadlines = FakeDeadlines()
        let loader = makeLoader(source: source, deadlines: deadlines)

        loader.startLoading()
        loader.startLoading()
        try #require(await waitFor { source.finished == 1 })

        #expect(await loader.load() == "Mozilla/5.0 (iPhone)")
        #expect(source.calls == 1)

        deadlines.passAll()
    }

    @Test func theFirstCallDoesNotWaitWhenTheDeadlinePassedSinceStartLoading() async throws {
        let source = FakeUserAgentSource(.stalled)
        let deadlines = FakeDeadlines()
        let loader = makeLoader(source: source, deadlines: deadlines)
        let results = TestCollector<String?>()

        loader.startLoading()
        try #require(await waitFor { deadlines.count == 1 })
        deadlines.pass(0)
        try? await Task.sleep(nanoseconds: 50_000_000)

        startCall(loader, into: results)
        try #require(await waitFor { results.count == 1 })

        #expect(results.values == [nil])
        #expect(source.calls == 1)
        #expect(deadlines.count == 1)

        deadlines.passAll()
        source.releaseStalled(with: nil)
    }
}

/// Waits until `condition` holds and returns whether it did. Between
/// checks it sleeps a millisecond, so the loader's tasks get their turn on
/// the main actor. The limit is a number of checks, not a time: a CI
/// runner can stall this process for minutes, and a stalled process makes
/// no checks, so a stall cannot use the limit up. Call it inside
/// `#require`, so a test ends where its condition did not come true.
@MainActor
private func waitFor(checks: Int = 10_000, _ condition: () -> Bool) async -> Bool {
    for _ in 0..<checks {
        if condition() {
            return true
        }
        try? await Task.sleep(nanoseconds: 1_000_000)
    }
    return condition()
}

/// Stands in for the loader's sleep: every deadline waits until the test
/// passes it.
@MainActor
private final class FakeDeadlines {
    private var waiting: [CheckedContinuation<Void, Never>?] = []
    private var allPassed = false
    private(set) var durations: [UInt64] = []

    var count: Int { durations.count }

    func wait(_ nanoseconds: UInt64) async {
        durations.append(nanoseconds)
        if allPassed {
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    func pass(_ index: Int) {
        guard waiting.indices.contains(index) else {
            Issue.record("deadline \(index) was passed before the loader started it")
            return
        }
        waiting[index]?.resume()
        waiting[index] = nil
    }

    /// Ends a test: passes every deadline, also one that starts later.
    func passAll() {
        allPassed = true
        for index in waiting.indices {
            pass(index)
        }
    }
}

@MainActor
private final class FakeUserAgentSource {
    enum Answer {
        case immediately(String?)
        case stalled
    }

    private var answers: [Answer]
    private var waiting: [CheckedContinuation<String?, Never>] = []
    private(set) var calls = 0
    private(set) var finished = 0

    /// One answer per evaluation, in order; the last one repeats.
    init(_ answers: Answer...) {
        self.answers = answers
    }

    func next() async -> String? {
        calls += 1
        let answer = answers.count > 1 ? answers.removeFirst() : answers[0]
        let userAgent: String?
        switch answer {
        case .immediately(let value):
            userAgent = value
        case .stalled:
            userAgent = await withCheckedContinuation { waiting.append($0) }
        }
        finished += 1
        return userAgent
    }

    func releaseStalled(with userAgent: String?) {
        for continuation in waiting {
            continuation.resume(returning: userAgent)
        }
        waiting = []
    }
}
