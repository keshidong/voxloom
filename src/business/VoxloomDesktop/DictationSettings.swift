import Foundation
import SpeechFoundation

enum RecognitionModel: String {
    case qwen

    var promptByteLimit: Int { 512 }
    var title: String { "Qwen3-ASR 1.7B" }
}

enum DictationCorrectionModel: String, CaseIterable {
    case off, omni

    var title: String {
        switch self {
        case .off: "关闭纠错"
        case .omni: "Qwen3-Omni 音频复核"
        }
    }

    var downloadGroup: String? {
        switch self {
        case .off: nil
        case .omni: "omniCorrection"
        }
    }
}

struct DictationSettings: Equatable {
    let model: RecognitionModel = .qwen
    var trigger: DictationTrigger = .fn
    var language: RecognitionLanguage = .chinese
    var correctionModel: DictationCorrectionModel = .off
    var usesGPU = true
    var usesVoiceIsolation = false
    var vocabulary = ""
    var learnsVocabulary = false
    var omniDownloadGroup: String? { learnsVocabulary ? DictationCorrectionModel.omni.downloadGroup : correctionModel.downloadGroup }

    init() {}

    init(defaults: UserDefaults) {
        let saved = defaults.dictionary(forKey: Self.key)
        trigger = DictationTrigger(stored: saved?["trigger"] as? [String: Any]) ?? .fn
        language = (saved?["language"] as? String).flatMap(RecognitionLanguage.init(rawValue:)) ?? language
        correctionModel = (saved?["correctionModel"] as? String).flatMap(DictationCorrectionModel.init(rawValue:)) ?? .off
        usesGPU = saved?["gpu"] as? Bool ?? true
        usesVoiceIsolation = saved?["voiceIsolation"] as? Bool ?? usesVoiceIsolation
        vocabulary = saved?["vocabulary"] as? String ?? ""
        learnsVocabulary = saved?["learnsVocabulary"] as? Bool ?? false
    }

    func save(to defaults: UserDefaults) {
        defaults.set([
            "model": model.rawValue, "trigger": trigger.stored, "language": language.rawValue,
            "correctionModel": correctionModel.rawValue,
            "gpu": usesGPU, "vocabulary": vocabulary,
            "voiceIsolation": usesVoiceIsolation, "learnsVocabulary": learnsVocabulary
        ], forKey: Self.key)
    }

    private static let key = "dictation.settings"
}
