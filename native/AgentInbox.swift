import Foundation

// One reader owns a provider's stream. A separate task gets its own prompt
// boundary on that thread. Edits to a queued task travel with it, never as a
// steer to the task currently using the terminal.
// When no Decision model is configured/available, follow-ups delegate directly
// to the running Coding Agent (via mid-turn steer when supported, or queued in order).
@MainActor final class AgentInbox {
  struct Batch {
    var messages: [(number: Int, prompt: String)]
    var root: Int { messages[0].number }
    var prompt: String { messages.map(\.prompt).joined(separator: "\n") }
  }

  let access: TurnAccess
  private weak var session: AgentSession?
  private var routing: Task<Void, Never>?
  private var pending: [(Int, String)] = []
  private var queue: [Batch] = []
  private(set) var current: Int
  private var root: Int
  private let update: (String) -> Void

  var queuedCount: Int { queue.count }

  init(_ session: AgentSession, access: TurnAccess, first: Int, update: @escaping (String) -> Void)
  {
    self.session = session
    self.access = access
    self.update = update
    current = first
    root = first
    access.tasks[first] = "running"
    access.decided = { [weak session] keys in session?.cancelRequests(keys) }
  }

  func append(_ number: Int, prompt: String) {
    pending.append((number, prompt))
    guard routing == nil else { return }
    routing = Task { [weak self] in
      guard let self else { return }
      defer { routing = nil }
      while let (number, prompt) = pending.first {
        let pick = await access.route(number)
        guard !Task.isCancelled, let session, !session.stopped else { return }
        pending.removeFirst()
        do { try deliver(number, prompt, pick, session) } catch {
          session.close("未能送达补充消息，本次任务已停止")
          return
        }
      }
    }
  }

  private func deliver(
    _ number: Int, _ prompt: String, _ pick: DialogueState.Decision?, _ session: AgentSession
  ) throws {
    // Graceful no-decision-model behavior: never use keyword heuristics.
    // Hand follow-ups directly to the Coding Agent via steer (if supported) or sequential queue.
    guard let pick else {
      if session.supportsSteer {
        current = number
        try session.steer(prompt)
      } else {
        queue.append(Batch(messages: [(number, prompt)]))
        access.tasks[number] = "queued"
        update("已记下，当前任务完成后接着处理。")
      }
      return
    }

    let index = queue.firstIndex { $0.root == pick.target }
    if pick.relation == .progress {
      if index != nil {
        update("这件事还在排队，前一项还没完成。")
      } else if !session.requests.isEmpty {
        update("这件事在等你回复。")
      } else {
        update("还在处理，结果出来后告诉你。")
      }
      return
    }
    if let index, pick.relation != .separate {
      if pick.relation == .stop {
        let removed = queue.remove(at: index)
        access.tasks[removed.root] = nil
        update("已取消排队的任务。")
      } else {
        queue[index].messages.append((number, prompt))
        update("已补充到排队的任务。")
      }
      return
    }

    var message = prompt
    if !queue.isEmpty, pick.target != root,
      pick.relation != .separate, pick.relation != .aside
    {
      let outstanding = queue.flatMap(\.messages).sorted { $0.number < $1.number }
      for batch in queue { access.tasks[batch.root] = nil }
      queue.removeAll()
      message =
        "尚未开始的请求（按发言顺序）：\n"
        + outstanding.map(\.prompt).joined(separator: "\n") + "\n最新消息：\n" + prompt
    }

    if pick.relation == .separate || !session.supportsSteer {
      queue.append(Batch(messages: [(number, message)]))
      access.tasks[number] = "queued"
      update("已记下，接着处理。")
    } else if pick.relation == .aside {
      // Backchannel/acknowledgement — no need to interrupt running work.
      return
    } else {
      current = number
      try session.steer(message)
    }
  }

  func drain() async {
    while let routing, !Task.isCancelled { await routing.value }
  }

  func next() -> Batch? {
    guard !queue.isEmpty else { return nil }
    access.tasks[root] = nil
    let batch = queue.removeFirst()
    current = batch.messages.last!.number
    root = batch.root
    access.tasks[root] = "running"
    return batch
  }

  func clearQueued() {
    for batch in queue { access.tasks[batch.root] = nil }
    queue.removeAll()
  }

  func clear() {
    routing?.cancel()
    routing = nil
    pending.removeAll()
    queue.removeAll()
    access.interrupt()
  }
}
