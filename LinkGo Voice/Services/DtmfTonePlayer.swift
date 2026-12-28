import Foundation
import AudioToolbox

/// Plays standard iOS DTMF touch tones for keypad taps without interfering with CallKit/Linphone AVAudioSession.
enum DtmfTonePlayer {
    static func playTone(for key: String) {
        let soundID: SystemSoundID?
        switch key {
        case "0": soundID = 1200
        case "1": soundID = 1201
        case "2": soundID = 1202
        case "3": soundID = 1203
        case "4": soundID = 1204
        case "5": soundID = 1205
        case "6": soundID = 1206
        case "7": soundID = 1207
        case "8": soundID = 1208
        case "9": soundID = 1209
        case "*": soundID = 1210
        case "#": soundID = 1211
        default: soundID = nil
        }

        if let id = soundID {
            AudioServicesPlaySystemSound(id)
        }
    }
}
