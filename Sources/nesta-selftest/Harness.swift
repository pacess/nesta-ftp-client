import Foundation

// Minimal test harness. swift-testing's macros are unreliable with the Command Line Tools
// toolchain (no Xcode), so the unit tests run as a plain executable: `Scripts/test.sh`.

struct RequireFailed: Error {}

nonisolated(unsafe) var currentFailures: [String] = []

func expect(_ condition: @autoclosure () throws -> Bool, _ message: @autoclosure () -> String = "",
            file: StaticString = #fileID, line: UInt = #line) rethrows {
    if try !condition() { currentFailures.append("\(file):\(line) expectation failed \(message())") }
}

func require<T>(_ value: T?, file: StaticString = #fileID, line: UInt = #line) throws -> T {
    guard let value else {
        currentFailures.append("\(file):\(line) required value was nil")
        throw RequireFailed()
    }
    return value
}

func record(_ message: String, file: StaticString = #fileID, line: UInt = #line) {
    currentFailures.append("\(file):\(line) \(message)")
}

struct TestCase {
    let name: String
    let body: @MainActor () async throws -> Void
}

@MainActor
func runAll(_ tests: [TestCase], filter: String?) async -> Int32 {
    var failed = 0, passed = 0
    for t in tests where filter.map({ t.name.contains($0) }) ?? true {
        currentFailures = []
        let start = Date()
        do { try await t.body() } catch is RequireFailed {} catch { currentFailures.append("threw \(error)") }
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        if currentFailures.isEmpty {
            passed += 1
            print("✔ \(t.name) (\(ms) ms)")
        } else {
            failed += 1
            print("✘ \(t.name)")
            for f in currentFailures { print("    \(f)") }
        }
    }
    print(failed == 0 ? "✔ All \(passed) tests passed" : "✘ \(failed) failed, \(passed) passed")
    return failed == 0 ? 0 : 1
}
