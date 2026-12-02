import Foundation

/// Minimal test harness (the Command Line Tools cannot run XCTest/Swift Testing bundles).
struct TestFailure: Error, CustomStringConvertible {
    let message: String
    let file: String
    let line: Int
    var description: String { "\(URL(fileURLWithPath: file).lastPathComponent):\(line): \(message)" }
}

final class TestContext: @unchecked Sendable {
    static let shared = TestContext()
    private let lock = NSLock()
    private(set) var failures: [TestFailure] = []
    private(set) var expectations = 0

    func record(_ f: TestFailure) {
        lock.lock(); failures.append(f); lock.unlock()
    }
    func count() { lock.lock(); expectations += 1; lock.unlock() }
    func reset() { lock.lock(); failures.removeAll(); lock.unlock() }
}

func expect(_ condition: Bool, _ message: @autoclosure () -> String = "", file: String = #filePath, line: Int = #line) {
    TestContext.shared.count()
    if !condition {
        let m = message()
        TestContext.shared.record(TestFailure(message: m.isEmpty ? "expectation failed" : m, file: file, line: line))
    }
}

func expectEqual<T: Equatable>(_ a: T, _ b: T, _ message: @autoclosure () -> String = "", file: String = #filePath, line: Int = #line) {
    TestContext.shared.count()
    if a != b {
        let m = message()
        TestContext.shared.record(TestFailure(message: (m.isEmpty ? "" : m + ": ") + "\(String(describing: a)) != \(String(describing: b))", file: file, line: line))
    }
}

func expectThrows(_ message: @autoclosure () -> String = "expected an error", file: String = #filePath, line: Int = #line, _ body: () throws -> Void) {
    TestContext.shared.count()
    do {
        try body()
        TestContext.shared.record(TestFailure(message: message(), file: file, line: line))
    } catch {}
}

struct TestCase {
    let name: String
    let body: () async throws -> Void
}

@main
struct Runner {
    static func main() async {
        let filter = CommandLine.arguments.dropFirst().first
        let all = SyncEngineTests.all + DeletionCheckTests.all + DeletionNoticeTests.all + ExchangeCheckTests.all + ExchangeWatchTests.all + ExchangeWatchTests.reviewed + JournalTests.all + UtilTests.all + ProviderMappingTests.all + AuthTests.all + EventKitMappingTests.all
        var passed = 0, failed = 0
        let started = Date()
        for test in all where filter == nil || test.name.localizedCaseInsensitiveContains(filter!) {
            TestContext.shared.reset()
            var thrown: Error?
            do { try await test.body() } catch { thrown = error }
            let failures = TestContext.shared.failures
            if failures.isEmpty && thrown == nil {
                passed += 1
                print("  ✓ \(test.name)")
            } else {
                failed += 1
                print("  ✗ \(test.name)")
                for f in failures { print("      \(f)") }
                if let t = thrown { print("      threw: \(t)") }
            }
        }
        let secs = String(format: "%.2f", Date().timeIntervalSince(started))
        print("\n\(passed) passed, \(failed) failed in \(secs)s")
        exit(failed == 0 ? 0 : 1)
    }
}
