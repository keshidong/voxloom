import Foundation
import SpeechFoundation

enum RecognitionModel: String, CaseIterable {
    case qwen, qwen8Bit

    var promptByteLimit: Int { 512 }
    var title: String {
        switch self {
        case .qwen: "Qwen3-ASR 1.7B 4-bit"
        case .qwen8Bit: "Qwen3-ASR 1.7B 8-bit"
        }
    }

    var weightsDirectory: String {
        switch self {
        case .qwen: "Qwen3-ASR-1.7B-4bit"
        case .qwen8Bit: "Qwen3-ASR-1.7B-8bit"
        }
    }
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
    var model: RecognitionModel = .qwen
    var trigger: DictationTrigger = .fn
    var language: RecognitionLanguage = .chinese
    var correctionModel: DictationCorrectionModel = .off
    var usesVoiceIsolation = false
    var vocabulary = ""
    var learnsVocabulary = false
    var omniDownloadGroup: String? { learnsVocabulary ? DictationCorrectionModel.omni.downloadGroup : correctionModel.downloadGroup }

    init() {}

    init(defaults: UserDefaults) {
        let saved = defaults.dictionary(forKey: Self.key)
        model = (saved?["model"] as? String).flatMap(RecognitionModel.init(rawValue:)) ?? .qwen
        trigger = DictationTrigger(stored: saved?["trigger"] as? [String: Any]) ?? .fn
        language = (saved?["language"] as? String).flatMap(RecognitionLanguage.init(rawValue:)) ?? language
        correctionModel = (saved?["correctionModel"] as? String).flatMap(DictationCorrectionModel.init(rawValue:)) ?? .off
        usesVoiceIsolation = saved?["voiceIsolation"] as? Bool ?? usesVoiceIsolation
        vocabulary = saved?["vocabulary"] as? String ?? ""
        learnsVocabulary = saved?["learnsVocabulary"] as? Bool ?? false
    }

    func save(to defaults: UserDefaults) {
        defaults.set([
            "model": model.rawValue, "trigger": trigger.stored, "language": language.rawValue,
            "correctionModel": correctionModel.rawValue,
            "vocabulary": vocabulary,
            "voiceIsolation": usesVoiceIsolation, "learnsVocabulary": learnsVocabulary
        ], forKey: Self.key)
    }

    private static let key = "dictation.settings"
}
