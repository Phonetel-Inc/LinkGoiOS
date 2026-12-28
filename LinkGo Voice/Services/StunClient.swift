import Foundation
import Network

/// Lightweight RFC 5389 UDP STUN Binding client to discover the device's NAT-mapped public IP and port.
enum StunClient {
    enum StunError: LocalizedError {
        case invalidAddress
        case timeout
        case networkFailure(String)
        case invalidResponse

        var errorDescription: String? {
            switch self {
            case .invalidAddress: return "Invalid STUN server address."
            case .timeout: return "STUN request timed out."
            case .networkFailure(let detail): return "STUN network error: \(detail)"
            case .invalidResponse: return "Invalid or unrecognized STUN response."
            }
        }
    }

    static func testBinding(server: String, timeoutSeconds: TimeInterval = 4.0) async throws -> StunResult {
        let trimmed = server.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { throw StunError.invalidAddress }

        let parts = trimmed.split(separator: ":", maxSplits: 1)
        let host = String(parts[0])
        let portNum = parts.count > 1 ? (Int(parts[1]) ?? 3478) : 3478
        guard !host.isEmpty, let nwPort = NWEndpoint.Port(rawValue: UInt16(clamping: portNum)) else {
            throw StunError.invalidAddress
        }

        let startTime = Date()
        var transactionId = [UInt8](repeating: 0, count: 12)
        for i in 0..<12 {
            transactionId[i] = UInt8.random(in: 0...255)
        }

        // RFC 5389 Binding Request (20 bytes):
        // Type: 0x0001, Length: 0x0000, Magic Cookie: 0x2112A442, Transaction ID: 12 bytes
        var requestBytes: [UInt8] = [
            0x00, 0x01,
            0x00, 0x00,
            0x21, 0x12, 0xA4, 0x42
        ]
        requestBytes.append(contentsOf: transactionId)
        let requestData = Data(requestBytes)

        let connection = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: .udp)
        let queue = DispatchQueue(label: "net.ConnectedLink.LinkGoiOS.stun")

        return try await withCheckedThrowingContinuation { continuation in
            let lock = NSLock()
            var finished = false

            func finish(_ result: Result<StunResult, Error>) {
                lock.lock()
                if finished {
                    lock.unlock()
                    return
                }
                finished = true
                lock.unlock()
                connection.cancel()
                continuation.resume(with: result)
            }

            queue.asyncAfter(deadline: .now() + timeoutSeconds) {
                finish(.failure(StunError.timeout))
            }

            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    connection.send(content: requestData, completion: .contentProcessed { sendErr in
                        if let sendErr = sendErr {
                            finish(.failure(StunError.networkFailure(sendErr.localizedDescription)))
                            return
                        }
                        connection.receiveMessage { content, _, _, recvErr in
                            if let recvErr = recvErr {
                                finish(.failure(StunError.networkFailure(recvErr.localizedDescription)))
                                return
                            }
                            guard let data = content,
                                  let mapped = parseStunResponse(data, expectedTxId: transactionId) else {
                                finish(.failure(StunError.invalidResponse))
                                return
                            }
                            let elapsedMs = max(1, Int(Date().timeIntervalSince(startTime) * 1000))
                            finish(.success(StunResult(
                                publicIp: mapped.ip,
                                publicPort: mapped.port,
                                stunServer: "\(host):\(portNum)",
                                latencyMs: elapsedMs
                            )))
                        }
                    })
                case .failed(let err):
                    finish(.failure(StunError.networkFailure(err.localizedDescription)))
                default:
                    break
                }
            }

            connection.start(queue: queue)
        }
    }

    private static func parseStunResponse(_ data: Data, expectedTxId: [UInt8]) -> (ip: String, port: Int)? {
        let bytes = [UInt8](data)
        guard bytes.count >= 20 else { return nil }
        // Binding Success Response = 0x0101
        guard bytes[0] == 0x01, bytes[1] == 0x01 else { return nil }
        // Verify magic cookie
        guard bytes[4] == 0x21, bytes[5] == 0x12, bytes[6] == 0xA4, bytes[7] == 0x42 else { return nil }
        // Verify transaction ID
        guard Array(bytes[8..<20]) == expectedTxId else { return nil }

        var offset = 20
        var fallbackMapped: (String, Int)?

        while offset + 4 <= bytes.count {
            let attrType = (UInt16(bytes[offset]) << 8) | UInt16(bytes[offset + 1])
            let attrLen = Int((UInt16(bytes[offset + 2]) << 8) | UInt16(bytes[offset + 3]))
            offset += 4
            guard offset + attrLen <= bytes.count else { break }

            if attrType == 0x0020 && attrLen >= 8 {
                // XOR-MAPPED-ADDRESS
                let family = bytes[offset + 1]
                let xPort = ((UInt16(bytes[offset + 2]) << 8) | UInt16(bytes[offset + 3])) ^ 0x2112
                if family == 0x01 {
                    let b0 = bytes[offset + 4] ^ 0x21
                    let b1 = bytes[offset + 5] ^ 0x12
                    let b2 = bytes[offset + 6] ^ 0xA4
                    let b3 = bytes[offset + 7] ^ 0x42
                    return ("\(b0).\(b1).\(b2).\(b3)", Int(xPort))
                } else if family == 0x02 && attrLen >= 20 {
                    let mask: [UInt8] = [0x21, 0x12, 0xA4, 0x42] + expectedTxId
                    var raw = [UInt8](repeating: 0, count: 16)
                    for i in 0..<16 { raw[i] = bytes[offset + 4 + i] ^ mask[i] }
                    return (formatIPv6(raw), Int(xPort))
                }
            } else if attrType == 0x0001 && attrLen >= 8 {
                // MAPPED-ADDRESS fallback
                let family = bytes[offset + 1]
                let port = Int((UInt16(bytes[offset + 2]) << 8) | UInt16(bytes[offset + 3]))
                if family == 0x01 {
                    let ip = "\(bytes[offset + 4]).\(bytes[offset + 5]).\(bytes[offset + 6]).\(bytes[offset + 7])"
                    fallbackMapped = (ip, port)
                }
            }

            // Attributes are padded to 4-byte boundaries
            let padded = (attrLen + 3) & ~3
            offset += padded
        }

        return fallbackMapped
    }

    private static func formatIPv6(_ bytes: [UInt8]) -> String {
        stride(from: 0, to: 16, by: 2).map { i in
            String(format: "%02x%02x", bytes[i], bytes[i + 1])
        }.joined(separator: ":")
    }
}
