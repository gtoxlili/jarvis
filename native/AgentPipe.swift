import Darwin
import Foundation

// CLI stdout/stdin speak newline-delimited JSON. Decode off the main actor.
// A writer blocked on a slow child must not prevent cancellation or app exit.
@MainActor final class AgentPipe {
  private let writer = DispatchQueue(label: "work.gtio.jarvis.agent.send", qos: .userInitiated)
  private let output: FileHandle
  private var inbox = [Object]()
  private var waiter: CheckedContinuation<Object, Error>?
  private(set) var failure: Notice?
  private let duplex: Bool
  var closed: ((Notice) -> Void)?

  init(from: FileHandle, to: FileHandle) {
    output = to
    duplex = from === to
    _ = fcntl(to.fileDescriptor, F_SETNOSIGPIPE, 1)
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      var pending = Data()
      var block = [UInt8](repeating: 0, count: 32768)
      let fd = from.fileDescriptor
      defer { try? from.close() }
      func fail(_ reason: String) {
        DispatchQueue.main.async { [weak self] in self?.finish(Notice(reason)) }
      }
      while true {
        let count = block.withUnsafeMutableBytes { Darwin.read(fd, $0.baseAddress!, $0.count) }
        if count < 0 && errno == EINTR { continue }
        if count <= 0 {
          fail("命令行连接已关闭")
          return
        }
        var start = 0
        for i in 0..<count where block[i] == 10 {
          pending.append(contentsOf: block[start..<i])
          start = i + 1
          if pending.isEmpty { continue }
          // Trim optional trailing CR for CLIs emitting CRLF.
          if pending.last == 13 { pending.removeLast() }
          if pending.isEmpty { continue }
          guard let row = (try? JSONSerialization.jsonObject(with: pending)) as? Object else {
            // Skip stray non-JSON diagnostic lines written to stdout by some CLIs before RPC starts.
            let line = String(decoding: pending, as: UTF8.self).trimmingCharacters(
              in: .whitespacesAndNewlines)
            pending.removeAll(keepingCapacity: true)
            if line.hasPrefix("{") {
              fail("命令行没有返回有效的 JSON")
              return
            }
            continue
          }
          pending.removeAll(keepingCapacity: true)
          DispatchQueue.main.async { [weak self] in self?.accept(row) }
        }
        pending.append(contentsOf: block[start..<count])
        if pending.count > 8 * 1024 * 1024 {
          fail("命令行消息超过 8 MiB")
          return
        }
      }
    }
  }

  private func accept(_ row: Object) {
    guard failure == nil else { return }
    if let waiter {
      self.waiter = nil
      waiter.resume(returning: row)
    } else if inbox.count < 1024 {
      inbox.append(row)
    } else {
      finish(Notice("命令行消息积压"))
    }
  }

  func next() async throws -> Object {
    if let failure { throw failure }
    if !inbox.isEmpty { return inbox.removeFirst() }
    return try await withCheckedThrowingContinuation { waiter = $0 }
  }

  func write(_ row: Object) throws {
    if let failure { throw failure }
    var bytes = try JSONSerialization.data(
      withJSONObject: row, options: [.withoutEscapingSlashes, .sortedKeys])
    bytes.append(10)
    let frame = bytes
    writer.async { [weak self, output] in
      do { try output.write(contentsOf: frame) } catch {
        DispatchQueue.main.async { [weak self] in self?.finish(Notice("命令行没有接收消息")) }
      }
    }
  }

  func finish(_ error: Notice) {
    guard failure == nil else { return }
    failure = error
    if duplex {
      _ = shutdown(output.fileDescriptor, SHUT_RDWR)
    } else {
      writer.async { [output] in try? output.close() }
    }
    waiter?.resume(throwing: error)
    waiter = nil
    closed?(error)
  }
}
