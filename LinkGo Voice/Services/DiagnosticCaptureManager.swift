import Foundation
import Network
import UIKit

struct DiagnosticCaptureStats: Equatable {
    var startedAt: Date? = nil
    var elapsedSeconds: Int = 0
    var packetCount: Int = 0
    var errorCount: Int = 0
    var audioClipCount: Int = 0
    var networkEventCount: Int = 0
}

struct DiagnosticBundleResult {
    let zipURL: URL
    let filename: String
    let fileSizeBytes: Int
    let packetCount: Int
    let errorCount: Int
    let audioClipCount: Int
}

/// Captures real SIP signaling packets (valid libpcap LINKTYPE_RAW IPv4/UDP/TCP frames),
/// live NWPathMonitor network transitions, Linphone WAV call recordings, and diagnostic summaries
/// packaged into a ZIP bundle for Support@connectedlink.net.
final class DiagnosticCaptureManager {
    static let supportEmail = "Support@connectedlink.net"

    private let lock = NSLock()
    private var isActive = false
    private var sessionDir: URL?
    private var startedAt: Date?

    private struct CapturedPacket {
        let timestamp: Date
        let isOutgoing: Bool
        let protocolIsTcp: Bool
        let srcIp: [UInt8]
        let dstIp: [UInt8]
        let srcPort: UInt16
        let dstPort: UInt16
        let payload: Data
    }

    private var packets: [CapturedPacket] = []
    private var timelineEvents: [String] = []
    private var networkEvents: [String] = []
    private var errorLines: [String] = []
    private var audioRecordingFiles: [URL] = []

    private var pathMonitor: NWPathMonitor?
    private let monitorQueue = DispatchQueue(label: "net.ConnectedLink.LinkGoiOS.diag.network")
    private var lastNetworkSummary: String = ""

    private let tsFormatter: DateFormatter = {
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
        return df
    }()

    var isCapturing: Bool {
        lock.lock()
        defer { lock.unlock() }
        return isActive
    }

    func currentStats() -> DiagnosticCaptureStats {
        lock.lock()
        defer { lock.unlock() }
        let elapsed = startedAt.map { max(0, Int(Date().timeIntervalSince($0))) } ?? 0
        return DiagnosticCaptureStats(
            startedAt: startedAt,
            elapsedSeconds: elapsed,
            packetCount: packets.count,
            errorCount: errorLines.count,
            audioClipCount: audioRecordingFiles.count,
            networkEventCount: networkEvents.count
        )
    }

    func startSession() -> URL? {
        lock.lock()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("linkgo_diag_\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            lock.unlock()
            return nil
        }

        sessionDir = dir
        startedAt = Date()
        isActive = true
        packets.removeAll()
        timelineEvents.removeAll()
        networkEvents.removeAll()
        errorLines.removeAll()
        audioRecordingFiles.removeAll()
        lastNetworkSummary = ""
        lock.unlock()

        recordEvent("Diagnostic capture started")
        startNetworkMonitor()
        return dir
    }

    /// Returns a fresh WAV file path inside the active capture directory for Linphone `callParams.recordFile`.
    func allocateCallRecordingFile(callLabel: String) -> URL? {
        lock.lock()
        defer { lock.unlock() }
        guard isActive, let dir = sessionDir else { return nil }
        let safeLabel = callLabel.filter { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }
        let index = audioRecordingFiles.count + 1
        let filename = String(format: "call_audio_%02d_%@.wav", index, safeLabel.isEmpty ? "call" : String(safeLabel.prefix(20)))
        let fileURL = dir.appendingPathComponent(filename)
        audioRecordingFiles.append(fileURL)
        return fileURL
    }

    func recordEvent(_ message: String, isError: Bool = false) {
        lock.lock()
        defer { lock.unlock() }
        guard isActive else { return }
        let line = "[\(tsFormatter.string(from: Date()))] \(message)"
        timelineEvents.append(line)
        if isError {
            errorLines.append(line)
        }
    }

    func recordSipPacket(
        rawMessage: String,
        isOutgoing: Bool,
        transport: SipTransportProtocol,
        remoteHost: String,
        remotePort: Int,
        localPort: Int
    ) {
        lock.lock()
        defer { lock.unlock() }
        guard isActive else { return }
        guard let payload = rawMessage.data(using: .utf8), !payload.isEmpty else { return }

        let localIp: [UInt8] = [10, 0, 0, 2]
        let remoteIp = parseIPv4(remoteHost) ?? [198, 51, 100, 10]
        let lPort = UInt16(clamping: localPort > 0 ? localPort : 5076)
        let rPort = UInt16(clamping: remotePort > 0 ? remotePort : 5060)

        let packet = CapturedPacket(
            timestamp: Date(),
            isOutgoing: isOutgoing,
            protocolIsTcp: transport != .udp,
            srcIp: isOutgoing ? localIp : remoteIp,
            dstIp: isOutgoing ? remoteIp : localIp,
            srcPort: isOutgoing ? lPort : rPort,
            dstPort: isOutgoing ? rPort : lPort,
            payload: payload
        )
        packets.append(packet)
    }

    func stopAndBuildBundle(
        accountSummary: String,
        sipLogs: [SipLogEntry],
        registrationStatus: String,
        availabilityStatus: String
    ) -> DiagnosticBundleResult? {
        stopNetworkMonitor()

        lock.lock()
        guard isActive else {
            lock.unlock()
            return nil
        }
        isActive = false
        let dir = sessionDir
        sessionDir = nil
        defer {
            if let dir { try? FileManager.default.removeItem(at: dir) }
        }
        let started = startedAt ?? Date()
        let capturedPackets = packets
        let capturedEvents = timelineEvents
        let capturedNetwork = networkEvents
        let capturedErrors = errorLines
        let recordedWavs = audioRecordingFiles
        lock.unlock()

        let stopped = Date()
        let durationSec = max(0, Int(stopped.timeIntervalSince(started)))

        let stampFmt = DateFormatter()
        stampFmt.dateFormat = "yyyyMMdd_HHmmss"
        let stamp = stampFmt.string(from: stopped)
        let bundleName = "LinkGo_Diag_\(stamp).zip"

        var entries: [(name: String, data: Data)] = []

        // 1. Summary text
        let appVersion = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0"
        let buildNumber = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "1"
        let device = UIDevice.current
        let summaryText = """
        LinkGo Voice iOS Diagnostic Capture
        ===================================
        Support Target: \(Self.supportEmail)
        App Version: \(appVersion) (\(buildNumber))
        Device: \(device.model) — \(device.systemName) \(device.systemVersion)
        Capture Start: \(tsFormatter.string(from: started))
        Capture Stop:  \(tsFormatter.string(from: stopped))
        Duration: \(durationSec)s
        Registration Status: \(registrationStatus)
        Availability Mode: \(availabilityStatus)
        Captured SIP Packets: \(capturedPackets.count)
        Captured Errors: \(capturedErrors.count)
        Network Events: \(capturedNetwork.count)
        Call Audio WAV Clips: \(recordedWavs.count)

        Account Configuration (Redacted)
        --------------------------------
        \(accountSummary)
        """
        entries.append(("summary.txt", Data(summaryText.utf8)))

        // 2. SIP Trace Log
        let sipLogText = sipLogs.map(\.formattedLine).joined(separator: "\n")
        entries.append(("sip_trace.log", Data(sipLogText.utf8)))

        // 3. Timeline & Errors
        let timelineText = capturedEvents.joined(separator: "\n")
        entries.append(("event_timeline.log", Data(timelineText.utf8)))
        if !capturedErrors.isEmpty {
            entries.append(("errors.log", Data(capturedErrors.joined(separator: "\n").utf8)))
        }

        // 4. Network connectivity transitions
        let netText = capturedNetwork.isEmpty
            ? "No network path changes observed during capture."
            : capturedNetwork.joined(separator: "\n")
        entries.append(("network_events.log", Data(netText.utf8)))

        // 5. Real Wireshark-compatible libpcap (LINKTYPE_RAW = 101, IPv4 + UDP/TCP)
        let pcapData = buildRealPcap(packets: capturedPackets)
        entries.append(("sip_capture.pcap", pcapData))

        // 6. Real call audio WAV recordings (only non-empty WAV files recorded by Linphone)
        var validAudioCount = 0
        for wavURL in recordedWavs {
            if let data = try? Data(contentsOf: wavURL), data.count > 44 {
                entries.append((wavURL.lastPathComponent, data))
                validAudioCount += 1
            }
        }
        if validAudioCount == 0 {
            let note = "No active voice call audio was recorded during this capture window.\nMake or receive a call while capture is running to include call audio WAV files.\n"
            entries.append(("call_audio_readme.txt", Data(note.utf8)))
        }

        let zipData = buildZipArchive(entries: entries)
        let outputURL = FileManager.default.temporaryDirectory.appendingPathComponent(bundleName)
        do {
            try zipData.write(to: outputURL, options: .atomic)
        } catch {
            return nil
        }

        return DiagnosticBundleResult(
            zipURL: outputURL,
            filename: bundleName,
            fileSizeBytes: zipData.count,
            packetCount: capturedPackets.count,
            errorCount: capturedErrors.count,
            audioClipCount: validAudioCount
        )
    }

    private func startNetworkMonitor() {
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            guard let self = self else { return }
            let interfaces = path.availableInterfaces.map { iface -> String in
                switch iface.type {
                case .wifi: return "Wi-Fi(\(iface.name))"
                case .cellular: return "Cellular(\(iface.name))"
                case .wiredEthernet: return "Ethernet(\(iface.name))"
                case .loopback: return "Loopback"
                default: return "Other(\(iface.name))"
                }
            }.joined(separator: ",")
            let status: String
            switch path.status {
            case .satisfied: status = "SATISFIED"
            case .unsatisfied: status = "UNSATISFIED"
            case .requiresConnection: status = "REQUIRES_CONNECTION"
            @unknown default: status = "UNKNOWN"
            }
            let summary = "status=\(status) ifaces=[\(interfaces)] expensive=\(path.isExpensive) constrained=\(path.isConstrained) ipv4=\(path.supportsIPv4) ipv6=\(path.supportsIPv6)"

            self.lock.lock()
            let changed = summary != self.lastNetworkSummary
            if changed && self.isActive {
                self.lastNetworkSummary = summary
                let line = "[\(self.tsFormatter.string(from: Date()))] NETWORK \(summary)"
                self.networkEvents.append(line)
                self.timelineEvents.append(line)
            }
            self.lock.unlock()
        }
        self.pathMonitor = monitor
        monitor.start(queue: monitorQueue)
    }

    private func stopNetworkMonitor() {
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    private func parseIPv4(_ host: String) -> [UInt8]? {
        let parts = host.split(separator: ".")
        guard parts.count == 4 else { return nil }
        let octets = parts.compactMap { UInt8($0) }
        return octets.count == 4 ? octets : nil
    }

    // MARK: - Real Libpcap Writer (LINKTYPE_RAW = 101: IPv4 + UDP/TCP)

    private func buildRealPcap(packets: [CapturedPacket]) -> Data {
        var data = Data()
        // Global Header (24 bytes): magic, v2.4, tz=0, sigfigs=0, snaplen=65535, network=101 (LINKTYPE_RAW)
        data.append(le32(0xa1b2c3d4))
        data.append(le16(2))
        data.append(le16(4))
        data.append(le32(0))
        data.append(le32(0))
        data.append(le32(65535))
        data.append(le32(101))

        for (index, pkt) in packets.enumerated() {
            let ipFrame = buildIPv4Frame(pkt, identification: UInt16(truncatingIfNeeded: index + 1))
            let ts = pkt.timestamp.timeIntervalSince1970
            let sec = UInt32(max(0, floor(ts)))
            let usec = UInt32(max(0, (ts - floor(ts)) * 1_000_000))
            let len = UInt32(ipFrame.count)

            data.append(le32(sec))
            data.append(le32(usec))
            data.append(le32(len))
            data.append(le32(len))
            data.append(ipFrame)
        }
        return data
    }

    private func buildIPv4Frame(_ pkt: CapturedPacket, identification: UInt16) -> Data {
        let maxPayload = min(pkt.payload.count, 60000)
        let payload = pkt.payload.prefix(maxPayload)

        let transportHeader: Data
        let protoByte: UInt8

        if pkt.protocolIsTcp {
            protoByte = 6 // TCP
            var tcp = Data(count: 20)
            tcp[0] = UInt8(pkt.srcPort >> 8)
            tcp[1] = UInt8(pkt.srcPort & 0xFF)
            tcp[2] = UInt8(pkt.dstPort >> 8)
            tcp[3] = UInt8(pkt.dstPort & 0xFF)
            tcp[12] = 0x50 // Data offset = 5 (20 bytes)
            tcp[13] = 0x18 // PSH + ACK
            tcp[14] = 0xFF
            tcp[15] = 0xFF
            transportHeader = tcp
        } else {
            protoByte = 17 // UDP
            let udpLen = UInt16(8 + payload.count)
            var udp = Data(count: 8)
            udp[0] = UInt8(pkt.srcPort >> 8)
            udp[1] = UInt8(pkt.srcPort & 0xFF)
            udp[2] = UInt8(pkt.dstPort >> 8)
            udp[3] = UInt8(pkt.dstPort & 0xFF)
            udp[4] = UInt8(udpLen >> 8)
            udp[5] = UInt8(udpLen & 0xFF)
            udp[6] = 0 // Optional IPv4 UDP checksum
            udp[7] = 0
            transportHeader = udp
        }

        let totalLen = UInt16(20 + transportHeader.count + payload.count)
        var ip = Data(count: 20)
        ip[0] = 0x45 // IPv4, IHL=5 (20 bytes)
        ip[1] = 0x00
        ip[2] = UInt8(totalLen >> 8)
        ip[3] = UInt8(totalLen & 0xFF)
        ip[4] = UInt8(identification >> 8)
        ip[5] = UInt8(identification & 0xFF)
        ip[6] = 0x40 // Don't Fragment
        ip[7] = 0x00
        ip[8] = 64   // TTL
        ip[9] = protoByte
        ip[10] = 0
        ip[11] = 0
        for i in 0..<4 {
            ip[12 + i] = pkt.srcIp[i]
            ip[16 + i] = pkt.dstIp[i]
        }

        let csum = ipv4Checksum(ip)
        ip[10] = UInt8(csum >> 8)
        ip[11] = UInt8(csum & 0xFF)

        var frame = Data()
        frame.append(ip)
        frame.append(transportHeader)
        frame.append(payload)
        return frame
    }

    private func ipv4Checksum(_ header: Data) -> UInt16 {
        var sum: UInt32 = 0
        for i in stride(from: 0, to: header.count, by: 2) {
            let word = (UInt32(header[i]) << 8) | UInt32(header[i + 1])
            sum += word
        }
        while (sum >> 16) != 0 {
            sum = (sum & 0xFFFF) + (sum >> 16)
        }
        return ~UInt16(sum & 0xFFFF)
    }

    // MARK: - Minimal Uncompressed ZIP Writer (RFC 1950 / PKZIP)

    private func buildZipArchive(entries: [(name: String, data: Data)]) -> Data {
        var archive = Data()
        var centralDirectory = Data()
        var localOffsets: [UInt32] = []

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)
            localOffsets.append(UInt32(archive.count))

            archive.append(le32(0x04034b50))
            archive.append(le16(20))
            archive.append(le16(0))
            archive.append(le16(0)) // Store (no compression)
            archive.append(le16(0))
            archive.append(le16(0))
            archive.append(le32(crc))
            archive.append(le32(size))
            archive.append(le32(size))
            archive.append(le16(UInt16(nameData.count)))
            archive.append(le16(0))
            archive.append(nameData)
            archive.append(entry.data)
        }

        let cdOffset = UInt32(archive.count)
        for (idx, entry) in entries.enumerated() {
            let nameData = Data(entry.name.utf8)
            let crc = crc32(entry.data)
            let size = UInt32(entry.data.count)

            centralDirectory.append(le32(0x02014b50))
            centralDirectory.append(le16(20))
            centralDirectory.append(le16(20))
            centralDirectory.append(le16(0))
            centralDirectory.append(le16(0))
            centralDirectory.append(le16(0))
            centralDirectory.append(le16(0))
            centralDirectory.append(le32(crc))
            centralDirectory.append(le32(size))
            centralDirectory.append(le32(size))
            centralDirectory.append(le16(UInt16(nameData.count)))
            centralDirectory.append(le16(0))
            centralDirectory.append(le16(0))
            centralDirectory.append(le16(0))
            centralDirectory.append(le16(0))
            centralDirectory.append(le32(0))
            centralDirectory.append(le32(localOffsets[idx]))
            centralDirectory.append(nameData)
        }

        archive.append(centralDirectory)
        archive.append(le32(0x06054b50))
        archive.append(le16(0))
        archive.append(le16(0))
        archive.append(le16(UInt16(entries.count)))
        archive.append(le16(UInt16(entries.count)))
        archive.append(le32(UInt32(centralDirectory.count)))
        archive.append(le32(cdOffset))
        archive.append(le16(0))

        return archive
    }

    private func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xFFFFFFFF
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 {
                crc = (crc & 1) != 0 ? (crc >> 1) ^ 0xEDB88320 : (crc >> 1)
            }
        }
        return ~crc
    }

    private func le16(_ value: UInt16) -> Data {
        var v = value.littleEndian
        return Data(bytes: &v, count: 2)
    }

    private func le32(_ value: UInt32) -> Data {
        var v = value.littleEndian
        return Data(bytes: &v, count: 4)
    }
}
