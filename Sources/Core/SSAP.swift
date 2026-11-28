import CryptoKit
import Foundation
import Security

typealias Payload = [String: Any]

enum RemoteFailure: LocalizedError {
  case message(String)
  case rejected(String)
  case pairingRequired
  case certificate
  case timeout
  case closed

  var errorDescription: String? {
    switch self {
    case .message(let text), .rejected(let text): return text
    case .pairingRequired: return "Open Settings and pair with the TV again."
    case .certificate: return "The TV certificate did not match the saved pairing."
    case .timeout: return "The TV didn’t respond in time."
    case .closed: return "The TV connection closed before the command finished."
    }
  }
}

final class HTTPPolicy: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

final class PinnedTV: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  private let host: String
  private let lock = NSLock()
  private var fingerprint: String?
  private var rejected = false

  init(host: String, fingerprint: String?) {
    self.host = host
    self.fingerprint = fingerprint
  }

  var pin: String? { lock.withLock { fingerprint } }
  var wasRejected: Bool { lock.withLock { rejected } }

  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      challenge.protectionSpace.host == host,
      let trust = challenge.protectionSpace.serverTrust,
      let leaf = (SecTrustCopyCertificateChain(trust) as? [SecCertificate])?.first
    else {
      completionHandler(.cancelAuthenticationChallenge, nil)
      return
    }
    let received = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
      .map { String(format: "%02X", $0) }.joined()
    let matches = lock.withLock {
      if fingerprint == nil { fingerprint = received }
      let matches = fingerprint == received
      rejected = rejected || !matches
      return matches
    }
    completionHandler(
      matches ? .useCredential : .cancelAuthenticationChallenge,
      matches ? URLCredential(trust: trust) : nil)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse,
    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
  ) {
    completionHandler(nil)
  }
}

@MainActor
final class SSAP {
  private let host: String
  private let trust: PinnedTV
  private let transport: URLSession
  private var socket: URLSessionWebSocketTask?
  private var pointer: URLSessionWebSocketTask?
  private var reader: Task<Void, Never>?
  private var pointerReader: Task<Void, Never>?
  private var nextID = 0
  private var pending: [String: Waiting] = [:]
  private var subscriptions: [String: (Payload) -> Void] = [:]
  private(set) var isClosed = false
  var onDisconnect: ((Error) -> Void)?
  var pin: String? { trust.pin }

  private struct Waiting {
    let continuation: CheckedContinuation<Payload, Error>
    let timeout: Task<Void, Never>
    let registration: Bool
    let automatic: Bool
  }

  init(host: String, pin: String?) {
    self.host = host
    let trust = PinnedTV(host: host, fingerprint: pin)
    self.trust = trust
    let configuration = URLSessionConfiguration.ephemeral
    configuration.httpShouldSetCookies = false
    transport = URLSession(configuration: configuration, delegate: trust, delegateQueue: nil)
  }

  func pair(key: String?, automatic: Bool) async throws -> String {
    let stream = newSocket(URL(string: "wss://\(host):3001")!)
    socket = stream
    stream.resume()
    reader = Task { [weak self] in await self?.read(stream) }
    let permissions = [
      "LAUNCH", "CONTROL_AUDIO", "CONTROL_POWER", "CONTROL_INPUT_TV",
      "CONTROL_INPUT_MEDIA_PLAYBACK", "READ_INSTALLED_APPS", "READ_LAUNCH_POINTS",
      "READ_INPUT_DEVICE_LIST", "READ_RUNNING_APPS", "CONTROL_INPUT_TEXT",
      "CONTROL_MOUSE_AND_KEYBOARD",
    ]
    var registration: Payload = [
      "pairingType": "PROMPT",
      "manifest": ["manifestVersion": 1, "appVersion": "0.3", "permissions": permissions],
    ]
    if let key, !key.isEmpty { registration["client-key"] = key }
    let reply = try await exchange(
      ["id": "pair", "type": "register", "payload": registration],
      id: "pair", duration: automatic ? .seconds(8) : .seconds(60), registration: true,
      automatic: automatic
    )
    guard let connectedKey = (reply["client-key"] as? String) ?? key, !connectedKey.isEmpty else {
      throw RemoteFailure.pairingRequired
    }
    return connectedKey
  }

  func request(_ path: String, _ payload: Payload? = nil, duration: Duration = .seconds(5))
    async throws -> Payload
  {
    let id = identifier("r")
    do {
      return try await exchange(envelope(id, "request", path, payload), id: id, duration: duration)
    } catch let RemoteFailure.rejected(message) {
      throw RemoteFailure.rejected("\(message) (\(path))")
    }
  }

  func subscribe(_ path: String, receive: @escaping (Payload) -> Void) async throws {
    let id = identifier("s")
    subscriptions[id] = receive
    do { try await send(envelope(id, "subscribe", path, nil)) } catch {
      subscriptions.removeValue(forKey: id)
      throw error
    }
  }

  func notify(_ path: String, _ payload: Payload? = nil) async throws {
    try await send(envelope(identifier("n"), "request", path, payload))
  }

  func insert(_ text: String) async throws {
    // Some firmware applies insertText without acknowledging it.
    do {
      _ = try await request(
        "com.webos.service.ime/insertText", ["text": text, "replace": false], duration: .seconds(3))
    } catch RemoteFailure.timeout {}
  }

  func press(_ key: String) async throws {
    try Task.checkCancellation()
    guard !isClosed else { throw RemoteFailure.closed }
    let stream: URLSessionWebSocketTask
    if let pointer {
      stream = pointer
    } else {
      let reply = try await request("com.webos.service.networkinput/getPointerInputSocket")
      guard !isClosed else { throw RemoteFailure.closed }
      guard let path = reply["socketPath"] as? String, let url = URL(string: path),
        url.scheme == "wss", url.host == host, url.user == nil
      else {
        throw RemoteFailure.message("Unexpected button socket address.")
      }
      stream = newSocket(url)
      pointer = stream
      stream.resume()
      pointerReader = Task { [weak self] in
        while !Task.isCancelled {
          do { _ = try await stream.receive() } catch { break }
        }
        guard self?.pointer === stream else { return }
        self?.pointer = nil
      }
    }
    do {
      try await stream.send(.string("type:button\nname:\(key)\n\n"))
    } catch {
      if pointer === stream {
        pointer = nil
        stream.cancel(with: .goingAway, reason: nil)
      }
      throw error
    }
  }

  func icon(_ url: URL) async throws -> Data {
    guard !isClosed, url.scheme == "https", url.host == host, url.port == 3001,
      url.user == nil, url.path.hasPrefix("/resources/")
    else { throw RemoteFailure.closed }
    return try await boundedHTTP(url, session: transport, limit: 512 * 1024, timeout: 3)
  }

  func close() {
    guard !isClosed else { return }
    isClosed = true
    reader?.cancel()
    pointerReader?.cancel()
    socket?.cancel(with: .goingAway, reason: nil)
    pointer?.cancel(with: .goingAway, reason: nil)
    socket = nil
    pointer = nil
    transport.invalidateAndCancel()
    for id in Array(pending.keys) { finish(id, .failure(RemoteFailure.closed)) }
    subscriptions.removeAll()
  }

  private func exchange(
    _ frame: Payload, id: String, duration: Duration, registration: Bool = false,
    automatic: Bool = false
  ) async throws -> Payload {
    try Task.checkCancellation()
    guard !isClosed else { throw RemoteFailure.closed }
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        let timeout = Task { [weak self] in
          do { try await Task.sleep(for: duration) } catch { return }
          self?.finish(id, .failure(RemoteFailure.timeout))
        }
        pending[id] = Waiting(
          continuation: continuation, timeout: timeout, registration: registration,
          automatic: automatic)
        Task { [weak self] in
          guard let self, pending[id] != nil else { return }
          do { try await send(frame) } catch {
            finish(id, .failure(trust.wasRejected ? RemoteFailure.certificate : error))
          }
        }
      }
    } onCancel: {
      Task { @MainActor [weak self] in self?.finish(id, .failure(CancellationError())) }
    }
  }

  private func read(_ stream: URLSessionWebSocketTask) async {
    do {
      while !Task.isCancelled {
        let message = try await stream.receive()
        let data: Data
        switch message {
        case .data(let bytes): data = bytes
        case .string(let string): data = Data(string.utf8)
        @unknown default: throw RemoteFailure.closed
        }
        guard let frame = try JSONSerialization.jsonObject(with: data) as? Payload else {
          throw RemoteFailure.message("Unexpected TV response.")
        }
        receive(frame)
      }
    } catch {
      guard !isClosed else { return }
      let failure = trust.wasRejected ? RemoteFailure.certificate : error
      for id in Array(pending.keys) { finish(id, .failure(failure)) }
      close()
      onDisconnect?(failure)
    }
  }

  private func receive(_ frame: Payload) {
    let type = frame["type"] as? String
    let id = (frame["id"] as? String) ?? (type == "registered" ? "pair" : "")
    let payload = frame["payload"] as? Payload ?? [:]
    let error =
      type == "error"
      ? frame["error"] as? String ?? "TV rejected the command."
      : (payload["returnValue"] as? Bool) == false
        ? payload["errorText"] as? String ?? "TV rejected the command." : nil
    if let waiter = pending[id] {
      if let error {
        finish(id, .failure(RemoteFailure.rejected(error)))
      } else if !waiter.registration || type == "registered" {
        finish(id, .success(payload))
      } else if waiter.automatic, payload["pairingType"] as? String == "PROMPT" {
        finish(id, .failure(RemoteFailure.pairingRequired))
      }
    } else if error != nil {
      subscriptions.removeValue(forKey: id)
    } else {
      subscriptions[id]?(payload)
    }
  }

  private func finish(_ id: String, _ result: Result<Payload, Error>) {
    guard let waiter = pending.removeValue(forKey: id) else { return }
    waiter.timeout.cancel()
    waiter.continuation.resume(with: result)
  }

  private func send(_ frame: Payload) async throws {
    guard !isClosed, let socket else { throw RemoteFailure.closed }
    let data = try JSONSerialization.data(withJSONObject: frame)
    try await socket.send(.string(String(decoding: data, as: UTF8.self)))
  }

  private func identifier(_ prefix: String) -> String {
    nextID += 1
    return "\(prefix)\(nextID)"
  }

  private func envelope(_ id: String, _ type: String, _ path: String, _ payload: Payload?)
    -> Payload
  {
    ["id": id, "type": type, "uri": "ssap://\(path)", "payload": payload as Any? ?? NSNull()]
  }

  private func newSocket(_ url: URL) -> URLSessionWebSocketTask {
    let stream = transport.webSocketTask(with: url)
    stream.maximumMessageSize = 4 * 1024 * 1024
    return stream
  }
}

func boundedHTTP(_ url: URL, session: URLSession, limit: Int, timeout: TimeInterval) async throws
  -> Data
{
  let (bytes, response) = try await session.bytes(
    for: URLRequest(url: url, timeoutInterval: timeout))
  guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
    response.expectedContentLength <= Int64(limit)
  else {
    throw RemoteFailure.message("The resource could not be downloaded.")
  }
  var data = Data()
  if response.expectedContentLength > 0 {
    data.reserveCapacity(Int(response.expectedContentLength))
  }
  for try await byte in bytes {
    guard data.count < limit else { throw RemoteFailure.message("The resource is too large.") }
    data.append(byte)
  }
  return data
}
