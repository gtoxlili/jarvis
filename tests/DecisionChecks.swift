import Foundation

// contract: TypeSafe System One OpenAPI & DecisionEngine optionality invariant.
@MainActor func runDecisionChecks() async throws {
  // 1. Alias resolution: requesting "jev-latest" must accept resolved "jev-1.16.0" in response.model.
  var sheet = Judgment(["latest": ["number": 2, "owner": "先别改代码"]])
  sheet.ask(
    "relation", "How does this affect ongoing work?",
    [
      "extend": "Supplements existing task.",
      "revise": "Revises requirement.",
      "separate": "Independent request.",
    ])

  let validResponse: Object = [
    "model": "jev-1.16.0",
    "answers": [
      "relation": [
        "type": "choice",
        "choice": "revise",
        "probabilities": ["extend": 0.12, "revise": 0.85, "separate": 0.03],
      ]
    ],
  ]
  let decoded = try sheet.decode(validResponse)
  try expectEqual(decoded["relation"]?.name, "revise", "alias response should decode choice")
  try expect(decoded["relation"]?.above(0.8) == "revise", "probability threshold check")

  // 2. Rounding drift within < 0.01 tolerance (0.333 + 0.333 + 0.333 = 0.999) is accepted.
  let roundedResponse: Object = [
    "model": "custom-decision-v2",
    "answers": [
      "relation": [
        "type": "choice",
        "choice": "extend",
        "probabilities": ["extend": 0.334, "revise": 0.333, "separate": 0.332],
      ]
    ],
  ]
  let decodedRounded = try sheet.decode(roundedResponse)
  try expectEqual(decodedRounded["relation"]?.name, "extend", "minor rounding drift accepted")

  // 3. Reject empty model string.
  let badModel: Object = [
    "model": "",
    "answers": validResponse["answers"]!,
  ]
  do {
    _ = try sheet.decode(badModel)
    throw CheckFailure.failed("expected empty model to fail decode")
  } catch is Notice {}

  // 4. Reject boolean masquerading as NSNumber in probabilities.
  let boolProb: Object = [
    "model": "jev-1.16.0",
    "answers": [
      "relation": [
        "type": "choice",
        "choice": "revise",
        "probabilities": ["extend": false, "revise": true, "separate": 0.0],
      ]
    ],
  ]
  do {
    _ = try sheet.decode(boolProb)
    throw CheckFailure.failed("expected boolean probability to fail decode")
  } catch is Notice {}

  // 5. Reject probabilities whose sum deviates wildly from 1.0.
  let badSum: Object = [
    "model": "jev-1.16.0",
    "answers": [
      "relation": [
        "type": "choice",
        "choice": "revise",
        "probabilities": ["extend": 0.2, "revise": 0.5, "separate": 0.0],
      ]
    ],
  ]
  do {
    _ = try sheet.decode(badSum)
    throw CheckFailure.failed("expected bad probability sum to fail decode")
  } catch is Notice {}

  // 6. Reject unknown choice key not in supplied criteria.
  let unknownChoice: Object = [
    "model": "jev-1.16.0",
    "answers": [
      "relation": [
        "type": "choice",
        "choice": "hallucinated",
        "probabilities": ["hallucinated": 1.0],
      ]
    ],
  ]
  do {
    _ = try sheet.decode(unknownChoice)
    throw CheckFailure.failed("expected unknown choice to fail decode")
  } catch is Notice {}

  // 7. Disabled / unconfigured DecisionEngine returns nil cleanly without touching network.
  let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent(
    "jarvis-decision-test-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: tmpDir) }
  let store = ConfigStore(directory: tmpDir)
  let engine = DecisionEngine(store: store, services: Services())
  try expect(!engine.isReady, "unconfigured engine must not be ready")
  let nilResult = try await engine.ask(sheet)
  try expect(nilResult == nil, "unconfigured engine must return nil cleanly")
  let nilDelivery = try await engine.delivery(["items": [["kind": "answer", "detail": "done"]]])
  try expect(nilDelivery == nil, "unconfigured delivery must return nil cleanly")
}
