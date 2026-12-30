import Foundation

// Lightweight native Swift test runner (zero XCTest bundle overhead; runs directly via `swiftc`).
enum CheckFailure: Error, CustomStringConvertible {
  case failed(String)
  var description: String {
    switch self {
    case .failed(let msg): return msg
    }
  }
}

func expect(_ condition: @autoclosure () -> Bool, _ message: String, file: String = #file, line: Int = #line) throws {
  if !condition() {
    throw CheckFailure.failed("\(URL(fileURLWithPath: file).lastPathComponent):\(line): \(message)")
  }
}

func expectEqual<T: Equatable>(
  _ actual: T, _ expected: T, _ message: String = "", file: String = #file, line: Int = #line
) throws {
  if actual != expected {
    let prefix = message.isEmpty ? "" : "\(message): "
    throw CheckFailure.failed(
      "\(URL(fileURLWithPath: file).lastPathComponent):\(line): \(prefix)expected \(expected), got \(actual)")
  }
}

@main
struct TestMain {
  static func main() async {
    var passed = 0
    var failed = 0

    let suites: [(String, @MainActor () async throws -> Void)] = [
      ("DecisionChecks", runDecisionChecks),
      ("RealtimeChecks", runRealtimeChecks),
      ("AgentChecks", runAgentChecks),
      ("UpdaterChecks", runUpdaterChecks),
    ]

    for (name, runner) in suites {
      do {
        try await runner()
        print("PASS \(name)")
        passed += 1
      } catch {
        fputs("FAIL \(name): \(error)\n", stderr)
        failed += 1
      }
    }

    print("Native Swift checks complete: \(passed) passed, \(failed) failed")
    exit(failed == 0 ? 0 : 1)
  }
}
