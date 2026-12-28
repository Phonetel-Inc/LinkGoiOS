#if DEBUG
import Foundation
import CryptoKit
import Network
import Security

/// One bounded HTTPS exchange with the paired 362 pilot. No redirects, cookies,
/// connection reuse or credentials sent before the pinned TLS handshake completes.
nonisolated final class PilotEnrollment: @unchecked Sendable {
    // All mutable state, including cancellation and timeout, runs on this queue.
    private let queue = DispatchQueue(label: "net.ConnectedLink.LinkGoiOS.enrollment")
    private var connection: NWConnection?
    private var pending: CheckedContinuation<Int, Error>?
    private var cancelled = false
    private var sent = false
    private var response = Data()

    static func post(password: String, body: Data) async throws -> Int {
        guard password.utf8.count == 48, password.utf8.allSatisfy({
            (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0)
        }), (1...1024).contains(body.count) else { throw URLError(.badURL) }
        let headers = [
            "POST /v1/device HTTP/1.1", "Host: " + MobilePilot.host,
            "Authorization: Bearer " + password, "Content-Type: application/json",
            "Content-Length: \(body.count)", "Connection: close", "", ""
        ].joined(separator: "\r\n")
        return try await PilotEnrollment().exchange(Data(headers.utf8) + body)
    }

    private static func verify(_ trust: SecTrust) -> Bool {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first else { return false }
        let fingerprint = SHA256.hash(data: SecCertificateCopyData(leaf) as Data)
            .map { String(format: "%02x", $0) }.joined()
        let policy = SecPolicyCreateSSL(true, MobilePilot.host as CFString)
        return fingerprint == "756402b4d8bee9261e1b44031368d1cd830761d16c92483504ad818b56aec729" &&
            SecTrustSetPolicies(trust, policy) == errSecSuccess &&
            SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess &&
            SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess &&
            SecTrustEvaluateWithError(trust, nil)
    }

    private func exchange(_ request: Data) async throws -> Int {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    self.pending = continuation
                    guard !self.cancelled else { return self.finish(.failure(CancellationError())) }
                    self.start(request)
                }
            }
        } onCancel: {
            self.queue.async {
                self.cancelled = true
                self.finish(.failure(CancellationError()))
            }
        }
    }

    private func start(_ request: Data) {
        let tls = NWProtocolTLS.Options()
        sec_protocol_options_set_min_tls_protocol_version(tls.securityProtocolOptions, .TLSv12)
        sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "http/1.1")
        sec_protocol_options_set_verify_block(tls.securityProtocolOptions, { _, trust, complete in
            complete(Self.verify(sec_trust_copy_ref(trust).takeRetainedValue()))
        }, queue)
        let socket = NWConnection(host: NWEndpoint.Host(MobilePilot.host), port: 443,
                                  using: NWParameters(tls: tls, tcp: NWProtocolTCP.Options()))
        connection = socket
        socket.stateUpdateHandler = { state in
            guard let socket = self.connection else { return }
            switch state {
            case .ready:
                guard !self.sent else { return }
                self.sent = true
                socket.send(content: request, completion: .contentProcessed { error in
                    guard error == nil else { return self.finish(.failure(URLError(.networkConnectionLost))) }
                    self.readHeaders()
                })
            case .waiting(let error), .failed(let error):
                if case .tls = error { self.finish(.failure(URLError(.secureConnectionFailed))) }
                else { self.finish(.failure(URLError(.cannotConnectToHost))) }
            case .cancelled:
                self.finish(.failure(CancellationError()))
            default: break
            }
        }
        queue.asyncAfter(deadline: .now() + 5) { [weak self] in
            self?.finish(.failure(URLError(.timedOut)))
        }
        socket.start(queue: queue)
    }

    private func readHeaders() {
        connection?.receive(minimumIncompleteLength: 1, maximumLength: 8192 - response.count) {
            data, _, ended, error in
            if let data { self.response.append(data) }
            if let end = self.response.range(of: Data("\r\n\r\n".utf8)) {
                let header = String(decoding: self.response[..<end.lowerBound], as: UTF8.self)
                let fields = header.prefix(while: { !$0.isNewline }).split(separator: " ")
                guard fields.count >= 2, ["HTTP/1.0", "HTTP/1.1"].contains(fields[0]),
                      fields[1].count == 3, let status = Int(fields[1]), (200...599).contains(status)
                else { return self.finish(.failure(URLError(.badServerResponse))) }
                self.finish(.success(status))
            } else if self.response.count >= 8192 || ended || error != nil {
                self.finish(.failure(URLError(.badServerResponse)))
            } else {
                self.readHeaders()
            }
        }
    }

    private func finish(_ result: Result<Int, Error>) {
        guard let pending else { return }
        self.pending = nil
        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        pending.resume(with: result)
    }
}
#endif
