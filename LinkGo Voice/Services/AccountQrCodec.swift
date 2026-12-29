import Foundation
#if canImport(CoreImage)
import CoreImage.CIFilterBuiltins
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Shared LinkGo v1 payloads. Decode older iOS account links as well.
enum AccountQrCodec {
    static let primaryScheme = "linkgo"
    static let supportedSchemes: Set<String> = ["linkgo", "linkgovoice", "phome", "voxline"]
    private static let unreserved = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func encode(_ account: SipAccountConfig, includePassword: Bool = true) -> String {
        guard !(account.managedLine != nil && account.linkGoGateway == true),
              (1...65535).contains(account.port),
              !account.domain.trimmingCharacters(in: .whitespaces).isEmpty,
              !account.username.trimmingCharacters(in: .whitespaces).isEmpty else { return "" }
        var fields = [
            ("v", "1"), ("domain", account.domain), ("user", account.username),
            ("port", String(account.port)), ("transport", account.transport.rawValue)
        ]
        if includePassword { fields.append(("pass", account.password)) }
        fields += [("label", account.label), ("auth", account.authUsername), ("proxy", account.outboundProxy)]
        if account.codecPreference != .auto { fields.append(("codec", account.codecPreference.rawValue)) }
        if account.useStun { fields.append(("useStun", "1")) }
        if account.stunServer != "stun.l.google.com:19302" { fields.append(("stun", account.stunServer)) }
        if account.registerIntervalSec != 300 { fields.append(("interval", String(max(30, account.registerIntervalSec)))) }
        if !account.enablePushWake { fields.append(("push", "0")) }
        if account.linkGoGateway == true { fields.append(("gateway", "1")) }

        // Keys are fixed ASCII. Escape each value once, including literal + and %.
        var pairs: [String] = []
        for (key, value) in fields where !value.isEmpty {
            guard validField(value), let escaped = value.addingPercentEncoding(withAllowedCharacters: unreserved)
            else { return "" }
            pairs.append(key + "=" + escaped)
        }
        return primaryScheme + "://sip?" + pairs.joined(separator: "&")
    }

    static func validField(_ value: String) -> Bool {
        !value.unicodeScalars.contains { $0.properties.generalCategory == .control }
    }

    enum ImportRoute {
        case managed, directReview, directActivation
    }

    static func route(_ account: SipAccountConfig, managedByDefault: Bool, scannedInApp: Bool) -> ImportRoute {
        if managedByDefault {
            return ManagedLogin.supportsPBX(account) ? .managed : .directReview
        }
        return scannedInApp && canActivateOnScan(account) ? .directActivation : .directReview
    }

    // Only complete direct accounts scanned in the app can activate immediately.
    static func canActivateOnScan(_ account: SipAccountConfig) -> Bool {
        !account.password.isEmpty && account.linkGoGateway != true
    }

    static func validGatewayPassword(_ password: String) -> Bool {
        password.count == 48 && password.allSatisfy { $0.isHexDigit }
    }

    static func decode(_ rawPayload: String) -> SipAccountConfig? {
        if rawPayload.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("{") {
            return decodeJson(rawPayload)
        }
        guard validField(rawPayload) else { return nil }
        let payload = rawPayload.drop(while: { $0 == " " })
        guard let colon = payload.firstIndex(of: ":") else { return nil }
        let scheme = payload[..<colon].lowercased()
        let rest = payload[payload.index(after: colon)...]
        if scheme == "sip" || scheme == "sips" {
            return decodeSipUri(rest, isTls: scheme == "sips")
        }
        guard supportedSchemes.contains(scheme), rest.hasPrefix("//"),
              let query = rest.firstIndex(of: "?"), !rest.contains("#") else { return nil }

        // Split before decoding so escaped separators stay inside their field.
        // removingPercentEncoding keeps an unescaped + literal in older iOS codes.
        var params: [String: String] = [:]
        for pair in rest[rest.index(after: query)...].split(separator: "&") {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let key = parts[0].removingPercentEncoding, validField(key) else { return nil }
            guard parts.count == 2 else { continue }
            guard let value = parts[1].removingPercentEncoding, validField(value) else { return nil }
            params[key.lowercased()] = value
        }
        return buildAccount(from: params)
    }

    private static func decodeJson(_ raw: String) -> SipAccountConfig? {
        guard let object = try? JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any]
        else { return nil }
        var params: [String: String] = [:]
        for (key, value) in object {
            guard validField(key) else { return nil }
            if value is NSNull { continue }
            // JSON numbers and booleans both bridge to NSNumber.
            guard let text = (value as? String) ?? (value as? NSNumber)?.stringValue,
                  validField(text) else { return nil }
            params[key.lowercased()] = text
        }
        return buildAccount(from: params)
    }

    private static func buildAccount(from params: [String: String]) -> SipAccountConfig? {
        func first(_ keys: String...) -> String {
            for key in keys {
                if let value = params[key]?.trimmingCharacters(in: .whitespaces), !value.isEmpty {
                    return value
                }
            }
            return ""
        }
        func flag(_ text: String, default fallback: Bool) -> Bool {
            switch text.lowercased() {
            case "1", "true", "yes": return true
            case "0", "false", "no": return false
            default: return fallback
            }
        }

        let username = first("user", "username", "ext", "extension", "userid", "user_id", "sipuser", "sip_user", "account", "id")
        let domain = first("domain", "server", "host", "sipserver", "sip_server", "registrar", "pbx")
        guard !username.isEmpty, !domain.isEmpty else { return nil }

        let proto = first("transport", "proto", "protocol").uppercased()
        let transport = proto == "SIPS" ? SipTransportProtocol.tls : (SipTransportProtocol(rawValue: proto) ?? .udp)
        let portText = first("port", "sipport")
        guard let port = portText.isEmpty ? transport.defaultPort : Int(portText),
              (1...65535).contains(port) else { return nil }

        let label = first("label", "name", "accountname", "account_name", "displayname", "display_name", "title")
        let authUser = first("auth", "authuser", "auth_user", "authusername", "auth_username", "authid", "auth_id")
        // All whitespace, including a leading or trailing space, is significant in a credential.
        let password = ["pass", "password", "secret", "pwd", "pw"]
            .compactMap { params[$0] }.first { !$0.isEmpty } ?? ""
        let proxy = first("proxy", "outboundproxy", "outbound_proxy", "sipproxy", "sip_proxy", "outbound")
        let codec: SipCodec
        switch first("codec", "codecpreference", "codec_preference", "preferredcodec", "preferred_codec").uppercased() {
        case "PCMU", "ULAW", "MULAW", "G711U", "G.711U", "G711_ULAW": codec = .pcmu
        case "PCMA", "ALAW", "G711A", "G.711A", "G711_ALAW": codec = .pcma
        default: codec = .auto
        }

        let stunServer = first("stun", "stunserver", "stun_server")
        let useStun = flag(first("usestun", "use_stun", "stunenabled", "stun_enabled"), default: false)
        let intervalText = first("interval", "registerinterval", "register_interval", "registerintervalsec",
                                 "register_interval_sec", "expires", "expiry")
        let interval = max(30, Int(Int32(intervalText) ?? 300))
        let enablePush = flag(first("push", "enablepushwake", "enable_push_wake", "pushwake", "push_wake"), default: true)
        let gateway = first("gateway") == "1"
        if gateway {
            guard domain.range(of: "^[A-Za-z0-9.-]+$", options: .regularExpression) != nil,
                  proxy.isEmpty, !useStun, password.isEmpty || validGatewayPassword(password)
            else { return nil }
        }

        return SipAccountConfig(
            label: label.isEmpty ? "\(username)@\(domain)" : label,
            username: username,
            authUsername: authUser,
            password: password,
            domain: domain,
            outboundProxy: proxy,
            port: port,
            transport: transport,
            codecPreference: codec,
            stunServer: stunServer.isEmpty ? "stun.l.google.com:19302" : stunServer,
            useStun: useStun,
            registerIntervalSec: interval,
            enablePushWake: enablePush,
            linkGoGateway: gateway ? true : nil
        )
    }

    private static func decodeSipUri(_ uri: Substring, isTls: Bool) -> SipAccountConfig? {
        guard let decoded = uri.removingPercentEncoding, validField(decoded),
              let at = uri.firstIndex(of: "@") else { return nil }
        let credentials = uri[..<at].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
        guard let username = credentials.first?.removingPercentEncoding, !username.isEmpty else { return nil }
        let password = credentials.count == 2 ? credentials[1].removingPercentEncoding : ""
        guard let password else { return nil }

        // Parse authority separately so escaped delimiters in credentials cannot change the host.
        let target = uri[uri.index(after: at)...].prefix { $0 != "?" }
        let parts = target.split(separator: ";", omittingEmptySubsequences: false)
        guard let authority = parts.first, !authority.isEmpty, !authority.hasSuffix(":"),
              let server = URLComponents(string: "sip://" + authority),
              server.user == nil, server.path.isEmpty, server.fragment == nil,
              let host = server.host, !host.isEmpty else { return nil }
        let domain = host.contains(":") && !host.hasPrefix("[") ? "[\(host)]" : host
        var params = ["user": username, "pass": password, "domain": domain]
        if let port = server.port { params["port"] = String(port) }
        for param in parts.dropFirst() {
            let pair = param.split(separator: "=", maxSplits: 1)
            if pair.count == 2, pair[0].lowercased() == "transport" {
                params["transport"] = pair[1].removingPercentEncoding
            }
        }
        if isTls { params["transport"] = "TLS" }
        return buildAccount(from: params)
    }

    #if canImport(CoreImage)
    static func qrSymbol(from string: String, size: CGFloat) -> CIImage? {
        guard !string.isEmpty else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let symbol = filter.outputImage else { return nil }
        // Keep a white quiet zone and integer-sized modules when rendering the bitmap.
        let border = symbol.extent.insetBy(dx: -4, dy: -4)
        let white = CIImage(color: .white).cropped(to: border)
        let scale = max(1, floor(size / border.width))
        return symbol.composited(over: white)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
    }

    static func decodeQrPayload(from ciImage: CIImage) -> String? {
        let detector = CIDetector(ofType: CIDetectorTypeQRCode, context: nil,
                                  options: [CIDetectorAccuracy: CIDetectorAccuracyHigh])
        let features = detector?.features(in: ciImage) as? [CIQRCodeFeature] ?? []
        return features.compactMap(\.messageString).first(where: { !$0.isEmpty })
    }
    #endif

    #if canImport(UIKit)
    static func generateQrImage(from string: String, size: CGFloat = 260) -> UIImage? {
        guard let image = qrSymbol(from: string, size: size),
              let cgImage = CIContext().createCGImage(image, from: image.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }

    /// Renders a clean shareable LinkGo Voice QR provisioning card PNG.
    static func generateShareableQrCard(for account: SipAccountConfig, includePassword: Bool, vendor: Bool) -> UIImage? {
        let payload = encode(account, includePassword: includePassword)
        guard let qr = generateQrImage(from: payload, size: 520) else { return nil }

        let cardSize = CGSize(width: 720, height: 920)
        let renderer = UIGraphicsImageRenderer(size: cardSize)
        return renderer.image { ctx in
            let rect = CGRect(origin: .zero, size: cardSize)

            // Dark charcoal background matching brand
            UIColor(red: 0.08, green: 0.11, blue: 0.14, alpha: 1.0).setFill()
            ctx.fill(rect)

            // Header title
            let titleFont = UIFont.systemFont(ofSize: 38, weight: .heavy)
            let titleAttrs: [NSAttributedString.Key: Any] = [
                .font: titleFont,
                .foregroundColor: UIColor.white
            ]
            let subtitleAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 22, weight: .semibold),
                .foregroundColor: UIColor(red: 0.0, green: 0.56, blue: 0.84, alpha: 1.0)
            ]
            let captionAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 20, weight: .medium),
                .foregroundColor: UIColor(white: 0.78, alpha: 1.0)
            ]

            let title = NSMutableAttributedString(string: "LinkGo Voice", attributes: titleAttrs)
            let descriptor = titleFont.fontDescriptor
            if let italic = descriptor.withSymbolicTraits(descriptor.symbolicTraits.union(.traitItalic)) {
                title.addAttribute(.font, value: UIFont(descriptor: italic, size: titleFont.pointSize),
                                   range: (title.string as NSString).range(of: "Go"))
            }
            title.draw(at: CGPoint(x: (cardSize.width - title.size().width) / 2, y: 42))

            let sub = "SIP Account Provisioning QR" as NSString
            let subSize = sub.size(withAttributes: subtitleAttrs)
            sub.draw(at: CGPoint(x: (cardSize.width - subSize.width) / 2, y: 92), withAttributes: subtitleAttrs)

            // White rounded card behind QR
            let qrContainer = CGRect(x: 80, y: 150, width: 560, height: 560)
            let path = UIBezierPath(roundedRect: qrContainer, cornerRadius: 28)
            UIColor.white.setFill()
            path.fill()

            ctx.cgContext.interpolationQuality = .none
            qr.draw(in: qrContainer.insetBy(dx: 24, dy: 24))

            // Account summary footer
            let line1 = account.displayName(vendor: vendor) as NSString
            let l1Size = line1.size(withAttributes: titleAttrs)
            line1.draw(at: CGPoint(x: (cardSize.width - min(l1Size.width, 640)) / 2, y: 742), withAttributes: [
                .font: UIFont.systemFont(ofSize: 28, weight: .bold),
                .foregroundColor: UIColor.white
            ])

            let line2 = account.displayDetails(vendor: vendor) as NSString
            let l2Size = line2.size(withAttributes: captionAttrs)
            line2.draw(at: CGPoint(x: (cardSize.width - min(l2Size.width, 660)) / 2, y: 786), withAttributes: captionAttrs)

            let hasPassword = includePassword && !account.password.isEmpty
            let badge = (hasPassword ? "Includes SIP password — share securely" : "Password excluded — enter manually after scan") as NSString
            let badgeAttrs: [NSAttributedString.Key: Any] = [
                .font: UIFont.systemFont(ofSize: 18, weight: .semibold),
                .foregroundColor: hasPassword
                    ? UIColor(red: 0.96, green: 0.51, blue: 0.16, alpha: 1.0)
                    : UIColor(white: 0.65, alpha: 1.0)
            ]
            let bSize = badge.size(withAttributes: badgeAttrs)
            badge.draw(at: CGPoint(x: (cardSize.width - bSize.width) / 2, y: 836), withAttributes: badgeAttrs)
        }
    }

    /// Decodes a QR code string from a still image (e.g., imported from the iOS Photos library).
    static func decodeQrPayload(from image: UIImage) -> String? {
        guard let ciImage = CIImage(image: image) else { return nil }
        return decodeQrPayload(from: ciImage)
    }
    #endif
}
