import Foundation
import CallKit
import PushKit
import AVFoundation

protocol CallKitVoipDelegate: AnyObject {
    @MainActor func acceptsPush(line: String?, nonce: String?) -> Bool
    func didReceiveIncomingVoipPush(callUUID: UUID, payload: [AnyHashable: Any], completion: @escaping () -> Void)
    func didUpdateVoipPushToken(_ tokenHex: String)
    func didAnswerCallFromSystem(uuid: UUID)
    func didEndCallFromSystem(uuid: UUID)
    func didSetMuteFromSystem(uuid: UUID, isMuted: Bool)
    func didSetHoldFromSystem(uuid: UUID, isOnHold: Bool)
    func didSendDtmfFromSystem(uuid: UUID, digits: String)
    func didChangeCellularCallState(isRinging: Bool, isConnected: Bool)
}

final class CallKitAndPushManager: NSObject, PKPushRegistryDelegate, CXProviderDelegate, CXCallObserverDelegate {
    static let shared = CallKitAndPushManager()

    weak var delegate: CallKitVoipDelegate?

    private let provider: CXProvider
    private let callController = CXCallController()
    private let callObserver = CXCallObserver()
    private var pushRegistry: PKPushRegistry?
    private(set) var voipTokenHex: String = ""

    /// Dedicated background queues so AVAudioSession / Linphone audio activation never blocks the main thread.
    private let callKitQueue = DispatchQueue(label: "net.ConnectedLink.LinkGoiOS.callkit", qos: .userInitiated)
    private let audioQueue = DispatchQueue(label: "net.ConnectedLink.LinkGoiOS.audio", qos: .userInitiated)

    private let uuidLock = NSLock()
    private var trackedLinkGoUUIDs = Set<UUID>()
    private var lastCellularRinging = false
    private var lastCellularConnected = false

    private override init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = false
        config.maximumCallsPerCallGroup = 1
        config.maximumCallGroups = 1
        config.supportedHandleTypes = [.phoneNumber, .generic]
        config.includesCallsInRecents = true

        self.provider = CXProvider(configuration: config)
        super.init()
        self.provider.setDelegate(self, queue: callKitQueue)
        self.callObserver.setDelegate(self, queue: callKitQueue)
    }

    func registerForVoipPush() {
        let registry = PKPushRegistry(queue: .main)
        registry.delegate = self
        registry.desiredPushTypes = [.voIP]
        self.pushRegistry = registry
    }

    func trackLinkGoCall(uuid: UUID) {
        uuidLock.lock()
        trackedLinkGoUUIDs.insert(uuid)
        uuidLock.unlock()
    }

    func untrackLinkGoCall(uuid: UUID) {
        uuidLock.lock()
        trackedLinkGoUUIDs.remove(uuid)
        uuidLock.unlock()
    }

    func isLinkGoCall(uuid: UUID) -> Bool {
        uuidLock.lock()
        defer { uuidLock.unlock() }
        return trackedLinkGoUUIDs.contains(uuid)
    }

    var isExternalCellularCallActive: Bool {
        uuidLock.lock()
        let active = lastCellularRinging || lastCellularConnected
        uuidLock.unlock()
        return active
    }

    func ensureMicrophonePermission(completion: @escaping (Bool) -> Void) {
        if #available(iOS 17.0, *) {
            switch AVAudioApplication.shared.recordPermission {
            case .granted:
                completion(true)
            case .denied:
                completion(false)
            case .undetermined:
                AVAudioApplication.requestRecordPermission { granted in
                    DispatchQueue.main.async {
                        completion(granted)
                    }
                }
            @unknown default:
                completion(false)
            }
        } else {
            switch AVAudioSession.sharedInstance().recordPermission {
            case .granted:
                completion(true)
            case .denied:
                completion(false)
            case .undetermined:
                AVAudioSession.sharedInstance().requestRecordPermission { granted in
                    DispatchQueue.main.async {
                        completion(granted)
                    }
                }
            @unknown default:
                completion(false)
            }
        }
    }

    // MARK: - Outgoing & Incoming Call Reporting

    func reportOutgoingCall(uuid: UUID, handle: String, displayName: String) {
        trackLinkGoCall(uuid: uuid)
        let cxHandle = CXHandle(type: .generic, value: handle)
        let startAction = CXStartCallAction(call: uuid, handle: cxHandle)
        startAction.contactIdentifier = displayName
        let transaction = CXTransaction(action: startAction)
        callController.request(transaction) { error in
            if let error = error {
                print("[CallKit] Outgoing call request error: \(error.localizedDescription)")
            }
        }
    }

    func reportOutgoingCallConnecting(uuid: UUID) {
        provider.reportOutgoingCall(with: uuid, startedConnectingAt: Date())
    }

    func reportOutgoingCallConnected(uuid: UUID) {
        provider.reportOutgoingCall(with: uuid, connectedAt: Date())
    }

    func reportIncomingCall(uuid: UUID, handle: String, displayName: String, completion: ((Error?) -> Void)? = nil) {
        trackLinkGoCall(uuid: uuid)
        let update = CXCallUpdate()
        update.remoteHandle = CXHandle(type: .generic, value: handle)
        update.localizedCallerName = displayName
        update.hasVideo = false
        update.supportsHolding = true
        update.supportsDTMF = true

        provider.reportNewIncomingCall(with: uuid, update: update) { error in
            if let error = error {
                print("[CallKit] Incoming call report error: \(error.localizedDescription)")
            }
            DispatchQueue.main.async {
                completion?(error)
            }
        }
    }

    func requestAnswerCall(uuid: UUID) {
        let answerAction = CXAnswerCallAction(call: uuid)
        let transaction = CXTransaction(action: answerAction)
        callController.request(transaction) { error in
            if let error = error {
                print("[CallKit] Answer call request error: \(error.localizedDescription)")
            }
        }
    }

    func setMuted(uuid: UUID, isMuted: Bool) {
        let action = CXSetMutedCallAction(call: uuid, muted: isMuted)
        callController.request(CXTransaction(action: action)) { _ in }
    }

    func setHeld(uuid: UUID, isOnHold: Bool) {
        let action = CXSetHeldCallAction(call: uuid, onHold: isOnHold)
        callController.request(CXTransaction(action: action)) { _ in }
    }

    func endCall(uuid: UUID, isRemote: Bool = false, reason: CXCallEndedReason = .remoteEnded) {
        untrackLinkGoCall(uuid: uuid)
        if isRemote {
            provider.reportCall(with: uuid, endedAt: Date(), reason: reason)
        } else {
            let endAction = CXEndCallAction(call: uuid)
            let transaction = CXTransaction(action: endAction)
            callController.request(transaction) { [weak self] error in
                if error != nil {
                    self?.provider.reportCall(with: uuid, endedAt: Date(), reason: .remoteEnded)
                }
            }
        }
    }

    // MARK: - PKPushRegistryDelegate

    func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        guard type == .voIP else { return }
        let token = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
        self.voipTokenHex = token
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.didUpdateVoipPushToken(token)
        }
    }

    func pushRegistry(
        _ registry: PKPushRegistry,
        didReceiveIncomingPushWith payload: PKPushPayload,
        for type: PKPushType,
        completion: @escaping () -> Void
    ) {
        guard type == .voIP else {
            completion()
            return
        }

        // This registry runs on .main. Always report the VoIP push promptly, but
        // never show another line's caller in the incoming UI or system recents.
        let line = payload.dictionaryPayload["line"] as? String
        let nonce = payload.dictionaryPayload["linkgo"] as? String
        let validFields = (line != nil || payload.dictionaryPayload["line"] == nil)
            && (nonce != nil || payload.dictionaryPayload["linkgo"] == nil)
        let allowed = validFields && MainActor.assumeIsolated {
            delegate?.acceptsPush(line: line, nonce: nonce) == true
        }
        let callUUID = UUID()
        guard allowed else {
            reportIncomingCall(uuid: callUUID, handle: "LinkGo", displayName: "Incoming Call") { [weak self] _ in
                self?.endCall(uuid: callUUID, isRemote: true, reason: .failed)
                completion()
            }
            return
        }
        let caller = (payload.dictionaryPayload["caller"] as? String)
            ?? (payload.dictionaryPayload["from"] as? String)
            ?? "Incoming Call"
        let displayName = (payload.dictionaryPayload["displayName"] as? String) ?? caller
        // Apple requires every VoIP push to report a CallKit incoming call immediately.
        reportIncomingCall(uuid: callUUID, handle: caller, displayName: displayName) { [weak self] _ in
            self?.delegate?.didReceiveIncomingVoipPush(
                callUUID: callUUID,
                payload: payload.dictionaryPayload,
                completion: completion
            )
        }
    }

    // MARK: - CXProviderDelegate (runs on callKitQueue — never blocks main thread)

    func providerDidReset(_ provider: CXProvider) {
        audioQueue.async {
            LinphoneSipBridge.shared.setAudioSessionActive(false)
        }
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        configureAudioSessionAsync()
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        configureAudioSessionAsync()
        let uuid = action.callUUID
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.didAnswerCallFromSystem(uuid: uuid)
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        let uuid = action.callUUID
        untrackLinkGoCall(uuid: uuid)
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.didEndCallFromSystem(uuid: uuid)
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        let uuid = action.callUUID
        let muted = action.isMuted
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.didSetMuteFromSystem(uuid: uuid, isMuted: muted)
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXSetHeldCallAction) {
        let uuid = action.callUUID
        let held = action.isOnHold
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.didSetHoldFromSystem(uuid: uuid, isOnHold: held)
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, perform action: CXPlayDTMFCallAction) {
        let uuid = action.callUUID
        let digits = action.digits
        DispatchQueue.main.async { [weak self] in
            self?.delegate?.didSendDtmfFromSystem(uuid: uuid, digits: digits)
        }
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        audioQueue.async {
            LinphoneSipBridge.shared.setAudioSessionActive(true)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .linkGoAudioSessionDidActivate, object: audioSession)
            }
        }
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        audioQueue.async {
            LinphoneSipBridge.shared.setAudioSessionActive(false)
            DispatchQueue.main.async {
                NotificationCenter.default.post(name: .linkGoAudioSessionDidDeactivate, object: audioSession)
            }
        }
    }

    // MARK: - CXCallObserverDelegate (detects regular cellular / external calls)

    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        // Ignore our own LinkGo calls
        if isLinkGoCall(uuid: call.uuid) { return }

        let externalCalls = callObserver.calls.filter { !isLinkGoCall(uuid: $0.uuid) && !$0.hasEnded }
        let isRinging = externalCalls.contains { !$0.isOutgoing && !$0.hasConnected }
        let isConnected = externalCalls.contains { $0.hasConnected || $0.isOutgoing }

        uuidLock.lock()
        let changed = (isRinging != lastCellularRinging) || (isConnected != lastCellularConnected)
        lastCellularRinging = isRinging
        lastCellularConnected = isConnected
        uuidLock.unlock()

        if changed {
            DispatchQueue.main.async { [weak self] in
                self?.delegate?.didChangeCellularCallState(isRinging: isRinging, isConnected: isConnected)
            }
        }
    }

    // MARK: - Audio Session & Routing (off main thread)

    func configureAudioSessionAsync() {
        audioQueue.async {
            let session = AVAudioSession.sharedInstance()
            do {
                try session.setCategory(
                    .playAndRecord,
                    mode: .voiceChat,
                    options: [.allowBluetoothHFP, .allowBluetoothA2DP]
                )
                try session.setPreferredIOBufferDuration(0.02)
            } catch {
                print("[AudioSession] Configuration error: \(error.localizedDescription)")
            }
        }
    }

    func actualOutput() -> CallMediaSummary.Output {
        guard let output = AVAudioSession.sharedInstance().currentRoute.outputs.first else { return .unknown }
        switch output.portType {
        case .builtInReceiver: return .receiver
        case .builtInSpeaker: return .speaker
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE: return .bluetooth
        case .headphones: return .headphones
        default: return .external
        }
    }

    func isBluetoothRouteAvailable() -> Bool {
        let session = AVAudioSession.sharedInstance()
        let inputs = session.availableInputs ?? []
        return inputs.contains { port in
            port.portType == .bluetoothHFP || port.portType == .bluetoothA2DP || port.portType == .bluetoothLE
        }
    }

    func setAudioRoute(_ route: AudioRoute) {
        audioQueue.async {
            let session = AVAudioSession.sharedInstance()
            do {
                switch route {
                case .earpiece:
                    try session.overrideOutputAudioPort(.none)
                    if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                        try? session.setPreferredInput(builtIn)
                    }
                case .speaker:
                    try session.overrideOutputAudioPort(.speaker)
                case .bluetooth:
                    try session.overrideOutputAudioPort(.none)
                    if let btPort = session.availableInputs?.first(where: {
                        $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE || $0.portType == .bluetoothA2DP
                    }) {
                        try? session.setPreferredInput(btPort)
                    }
                }
            } catch {
                print("[AudioSession] Route switch error: \(error.localizedDescription)")
            }

            LinphoneSipBridge.shared.setAudioRoute(route)
        }
    }
}

extension Notification.Name {
    static let linkGoAudioSessionDidActivate = Notification.Name("linkGoAudioSessionDidActivate")
    static let linkGoAudioSessionDidDeactivate = Notification.Name("linkGoAudioSessionDidDeactivate")
}
