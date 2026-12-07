import Foundation
import HelperCore
import Network

/// One-shot HTTP listener on 127.0.0.1 that waits for the OAuth redirect to `/callback`.
/// All mutable state is touched only on `queue`.
final class LoopbackServer: @unchecked Sendable {
  private let queue = DispatchQueue(label: "MusicDisplay.LoopbackServer")
  private var listener: NWListener?
  private var startContinuation: CheckedContinuation<Bool, Never>?
  private var waitContinuation: CheckedContinuation<String?, Never>?
  private var cancelWaiters: [CheckedContinuation<Void, Never>] = []
  private var cancelled = false

  /// Binds the listener. Returns true once it is ready, false on bind failure (or after `cancel()`).
  func start() async -> Bool {
    await withCheckedContinuation { (cont: CheckedContinuation<Bool, Never>) in
      queue.async {
        guard !self.cancelled else { cont.resume(returning: false); return }
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: WebAPIConfig.port)!)
        guard let l = try? NWListener(using: params) else { cont.resume(returning: false); return }
        self.listener = l
        self.startContinuation = cont
        l.stateUpdateHandler = { [weak self] state in self?.stateChanged(state) }
        l.newConnectionHandler = { [weak self] conn in self?.handle(conn) }
        l.start(queue: self.queue)
        // Safety net: never hang if the listener reports neither .ready nor .failed.
        self.queue.asyncAfter(deadline: .now() + 2) { [weak self] in
          guard let self, self.startContinuation != nil else { return }
          self.resolveStart(false)
          self.finishWait(nil)
        }
      }
    }
  }

  /// Returns the request target (e.g. `/callback?code=…&state=…`) of the first `/callback`
  /// request, or nil on timeout, cancel or if not started. The listener is cancelled before returning.
  func waitForCallback(timeout: TimeInterval) async -> String? {
    await withCheckedContinuation { (cont: CheckedContinuation<String?, Never>) in
      queue.async {
        guard self.listener != nil, !self.cancelled else { cont.resume(returning: nil); return }
        self.waitContinuation = cont
        self.queue.asyncAfter(deadline: .now() + timeout) { [weak self] in self?.finishWait(nil) }
      }
    }
  }

  /// Ends any pending start/wait with failure and returns once the port is released
  /// (the listener reached .cancelled), or after a 1 s safety timeout.
  func cancel() async {
    await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
      queue.async {
        self.cancelled = true
        self.resolveStart(false)
        self.finishWait(nil)
        guard let l = self.listener else { cont.resume(); return }
        self.cancelWaiters.append(cont)
        l.cancel()
        self.queue.asyncAfter(deadline: .now() + 1) { [weak self] in self?.releaseCancelWaiters() }
      }
    }
  }

  private func stateChanged(_ state: NWListener.State) {
    switch state {
    case .ready:
      resolveStart(true)
    case .failed(let error):
      NSLog("MusicDisplay: loopback listener failed: \(error)")
      listener?.cancel()
      listener = nil
      resolveStart(false)
      finishWait(nil)
      releaseCancelWaiters()
    case .cancelled:
      listener = nil
      resolveStart(false)
      finishWait(nil)
      releaseCancelWaiters()
    default:
      break
    }
  }

  private func resolveStart(_ ok: Bool) {
    guard let cont = startContinuation else { return }
    startContinuation = nil
    cont.resume(returning: ok)
  }

  private func releaseCancelWaiters() {
    let waiters = cancelWaiters
    cancelWaiters = []
    for w in waiters { w.resume() }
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
      if isCallback { self?.finishWait(target) }
    })
  }

  private func finishWait(_ result: String?) {
    guard let cont = waitContinuation else { return }
    waitContinuation = nil
    listener?.cancel()
    cont.resume(returning: result)
  }
}
