import Foundation
import Network
import NetworkExtension

// A re-signed build may return nil from sendProviderMessage even though the
// tunnel works. Keep a session-authenticated, loopback-only fallback independent
// of App Groups. No account credentials or VPN keys travel on this channel.
enum ProviderControlChannel {
    static let portKey = "vbridgeControlPort"
    static let tokenKey = "vbridgeControlToken"
    private static let limit = 128 * 1024

    static func send(_ message: Data, session: NETunnelProviderSession,
                     configuration: [String: Any], completion: @escaping (Data?) -> Void) {
        DispatchQueue.main.async {
            var completed = false
            var startedFallback = false
            var exchange: Frame?
            let finish: (Data?) -> Void = { data in
                guard !completed else { return }
                completed = true
                exchange?.close()
                exchange = nil
                completion(data)
            }
            let fallback: () -> Void = {
                guard !completed, !startedFallback else { return }
                startedFallback = true
                guard let port = configuration[portKey] as? Int, (49152...65535).contains(port),
                      let token = configuration[tokenKey] as? String, !token.isEmpty,
                      let body = try? JSONSerialization.data(withJSONObject: [
                        "token": token, "message": message.base64EncodedString()
                      ]), let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)) else { finish(nil); return }
                let connection = NWConnection(host: "127.0.0.1", port: endpointPort, using: .tcp)
                let frame = Frame(connection)
                exchange = frame
                frame.start {
                    frame.write(body) {
                        frame.read { finish($0) }
                    }
                }
                frame.onFailure = { finish(nil) }
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { fallback() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { finish(nil) }
            do {
                try session.sendProviderMessage(message) { response in
                    DispatchQueue.main.async {
                        if let response { finish(response) } else { fallback() }
                    }
                }
            } catch { fallback() }
        }
    }

    final class Server {
        private var listener: NWListener?
        private var frames: [UUID: Frame] = [:]
        // All operations, including stop, run on the main queue.
        func start(configuration: [String: Any], handler: @escaping (Data, @escaping (Data?) -> Void) -> Void) throws {
            guard let port = configuration[portKey] as? Int, (49152...65535).contains(port),
                  let token = configuration[tokenKey] as? String, !token.isEmpty,
                  let endpointPort = NWEndpoint.Port(rawValue: UInt16(port)) else { return }
            let parameters = NWParameters.tcp
            parameters.allowLocalEndpointReuse = true
            parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: endpointPort)
            let listener = try NWListener(using: parameters)
            self.listener = listener
            listener.newConnectionHandler = { [weak self] connection in
                guard let self, self.frames.count < 8 else { connection.cancel(); return }
                let id = UUID()
                let frame = Frame(connection)
                self.frames[id] = frame
                let close: () -> Void = { [weak self] in self?.frames.removeValue(forKey: id)?.close() }
                frame.onFailure = { close() }
                DispatchQueue.main.asyncAfter(deadline: .now() + 8) { close() }
                frame.start {
                    frame.read { body in
                        guard let body,
                              let envelope = (try? JSONSerialization.jsonObject(with: body)) as? [String: String],
                              envelope["token"] == token,
                              let encoded = envelope["message"], let message = Data(base64Encoded: encoded),
                              let command = (try? JSONSerialization.jsonObject(with: message)) as? [String: Any],
                              let name = command["command"] as? String,
                              ["get_runtime_status", "set_bypass", "get_provider_diagnostics"].contains(name) else { close(); return }
                        handler(message) { response in
                            DispatchQueue.main.async {
                                guard self.frames[id] != nil else { return }
                                frame.write(response ?? Data()) { close() }
                            }
                        }
                    }
                }
            }
            listener.start(queue: .main)
        }
        func stop() {
            listener?.cancel(); listener = nil
            for frame in frames.values { frame.close() }
            frames.removeAll()
        }
    }

    private final class Frame {
        let connection: NWConnection
        var onFailure: (() -> Void)?
        init(_ connection: NWConnection) { self.connection = connection }
        func start(ready: @escaping () -> Void) {
            connection.stateUpdateHandler = { [weak self] state in
                switch state {
                case .ready: ready()
                case .failed, .cancelled: self?.onFailure?()
                default: break
                }
            }
            connection.start(queue: .main)
        }
        func close() { connection.stateUpdateHandler = nil; connection.cancel() }
        func write(_ body: Data, completion: @escaping () -> Void) {
            guard body.count <= limit else { onFailure?(); return }
            let size = UInt32(body.count)
            var framed = Data([UInt8((size >> 24) & 255), UInt8((size >> 16) & 255), UInt8((size >> 8) & 255), UInt8(size & 255)])
            framed.append(body)
            connection.send(content: framed, completion: .contentProcessed { [weak self] error in
                if error != nil { self?.onFailure?() } else { completion() }
            })
        }
        func read(completion: @escaping (Data?) -> Void) {
            receive(count: 4) { [weak self] header in
                guard let self, let header else { completion(nil); return }
                let length = header.reduce(0) { ($0 << 8) | Int($1) }
                guard length <= limit else { completion(nil); return }
                if length == 0 { completion(Data()); return }
                self.receive(count: length, completion: completion)
            }
        }
        private func receive(count: Int, collected: Data = Data(), completion: @escaping (Data?) -> Void) {
            connection.receive(minimumIncompleteLength: 1, maximumLength: count - collected.count) { [weak self] data, _, ended, error in
                var result = collected
                if let data { result.append(data) }
                if result.count == count { completion(result) }
                else if error != nil || ended { completion(nil) }
                else { self?.receive(count: count, collected: result, completion: completion) }
            }
        }
    }
}
