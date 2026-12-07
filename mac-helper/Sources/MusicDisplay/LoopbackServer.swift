import Foundation
import HelperCore
import Network

/// One-shot HTTP listener on 127.0.0.1 that waits for the OAuth redirect to `/callback`.
/// All mutable state is touched only on `queue`.
final class LoopbackServer: @unchecked Sendable {
  private let queue = DispatchQueue(label: "MusicDisplay.LoopbackServer")
  private var listener: NWListener?
  private var continuation: CheckedContinuation<String?, Never>?
  private var cancelled = false

  /// Returns the request target (e.g. `/callback?code=…&state=…`) of the first `/callback`
  /// request, or nil on timeout or bind failure. The listener is always cancelled before returning.
  func waitForCallback(timeout: TimeInterval) async -> String? {
    await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
      queue.async {
        self.continuation = cont
        if self.cancelled { self.finish(nil) } else { self.start(timeout: timeout) }
      }
    }
  }

  /// Ends a pending (or future) wait with nil and releases the port.
  func cancel() {
    queue.async {
      self.cancelled = true
      self.finish(nil)
    }
  }

  private func start(timeout: TimeInterval) {
    let params = NWParameters.tcp
    params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: WebAPIConfig.port)!)
    guard let l = try? NWListener(using: params) else {
      finish(nil)
      return
    }
    listener = l
    l.stateUpdateHandler = { [weak self] state in
      if case .failed(let error) = state {
        NSLog("MusicDisplay: loopback listener failed: \(error)")
        self?.finish(nil)
      }
    }
    l.newConnectionHandler = { [weak self] conn in
      self?.handle(conn)
    }
    l.start(queue: queue)
    queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finish(nil) }
  }

  private func handle(_ conn: NWConnection) {
    conn.start(queue: queue)
    receive(conn, buffer: Data())
  }

  private func receive(_ conn: NWConnection, buffer: Data) {
    conn.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] data, _, isComplete, error in
      guard let self else { conn.cancel(); return }
      var buf = buffer
      if let data { buf.append(data) }
      if let end = buf.range(of: Data("\r\n".utf8)) {
        let line = String(decoding: buf[buf.startIndex..<end.lowerBound], as: UTF8.self)
        self.respond(conn, requestLine: line)
      } else if error != nil || isComplete || buf.count >= 8192 {
        conn.cancel()
      } else {
        self.receive(conn, buffer: buf)
      }
    }
  }

  private func respond(_ conn: NWConnection, requestLine: String) {
    let parts = requestLine.split(separator: " ")
    let target = parts.count >= 2 ? String(parts[1]) : ""
    let isCallback = target == "/callback" || target.hasPrefix("/callback?")
    let status = isCallback ? "200 OK" : "404 Not Found"
    let body = isCallback ? "<html><body>Music Display: you can close this tab.</body></html>" : "Not found"
    let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
    conn.send(content: Data((head + body).utf8), completion: .contentProcessed { [weak self] _ in
      conn.cancel()
      if isCallback { self?.finish(target) }
    })
  }

  private func finish(_ result: String?) {
    guard let cont = continuation else { return }
    continuation = nil
    listener?.cancel()
    listener = nil
    cont.resume(returning: result)
  }
}
