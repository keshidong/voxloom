import Foundation
import Testing
@testable import VoxloomDesktop

struct DictationSettingsTests {
    @Test func recognitionDefaultsToChineseAndKeepsAnExplicitLanguage() throws {
        let identifier = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: identifier))
        defer { defaults.removePersistentDomain(forName: identifier) }

        #expect(DictationSettings().language == .chinese)
        #expect(DictationSettings(defaults: defaults).language == .chinese)
        defaults.set(["language": "unknown"], forKey: "dictation.settings")
        #expect(DictationSettings(defaults: defaults).language == .chinese)

        var selected = DictationSettings()
        selected.language = .automatic
        selected.save(to: defaults)
        #expect(DictationSettings(defaults: defaults).language == .automatic)
    }

    @Test func correctionIsOffByDefaultAndCanBeEnabled() throws {
        let identifier = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: identifier))
        defer { defaults.removePersistentDomain(forName: identifier) }

        #expect(DictationSettings().correctionModel == .off)
        #expect(DictationSettings(defaults: defaults).correctionModel == .off)

        defaults.set(["language": "zh"], forKey: "dictation.settings")
        var settings = DictationSettings(defaults: defaults)
        #expect(settings.correctionModel == .off)

        settings.correctionModel = .omni
        settings.save(to: defaults)
        #expect(DictationSettings(defaults: defaults).correctionModel == .omni)
    }

    @Test func retiredTextCorrectionSettingsLoadWithCorrectionOff() throws {
        let identifier = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: identifier))
        defer { defaults.removePersistentDomain(forName: identifier) }

        defaults.set(["correctionModel": "text", "correction": true], forKey: "dictation.settings")
        #expect(DictationSettings(defaults: defaults).correctionModel == .off)

        defaults.set(["correction": true], forKey: "dictation.settings")
        #expect(DictationSettings(defaults: defaults).correctionModel == .off)

        defaults.set(["correctionModel": "unknown"], forKey: "dictation.settings")
        #expect(DictationSettings(defaults: defaults).correctionModel == .off)

        defaults.set(["correctionModel": "omni", "correction": true], forKey: "dictation.settings")
        #expect(DictationSettings(defaults: defaults).correctionModel == .omni)
    }

    @Test func savedModelsAndOptionsLoadIntoANewSettingsInstance() throws {
        let identifier = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: identifier))
        defer { defaults.removePersistentDomain(forName: identifier) }
        #expect(DictationSettings(defaults: defaults) == DictationSettings())
        var settings = DictationSettings()
        settings.language = .english
        settings.usesVoiceIsolation = true
        settings.vocabulary = "Core Audio"
        settings.save(to: defaults)
        #expect(DictationSettings(defaults: try #require(UserDefaults(suiteName: identifier))) == settings)
    }

    @Test func higherPrecisionModelSelectionSurvivesSettingsRoundTrip() throws {
        let identifier = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: identifier))
        defer { defaults.removePersistentDomain(forName: identifier) }
        defaults.set(["model": "qwen8Bit", "language": "en", "correctionModel": "omni",
                      "learnsVocabulary": true], forKey: "dictation.settings")
        let settings = DictationSettings(defaults: defaults)
        #expect(settings.model.rawValue == "qwen8Bit")
        #expect(settings.language == .english)
        #expect(settings.correctionModel == .omni)
        #expect(settings.learnsVocabulary)
        settings.save(to: defaults)
        #expect(DictationSettings(defaults: defaults) == settings)
    }

    @Test(arguments: ["whisperTiny", "whisperBase", "whisperTurbo"])
    func olderWhisperSelectionsUseQwenAndKeepOtherSettings(savedModel: String) throws {
        let identifier = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: identifier))
        defer { defaults.removePersistentDomain(forName: identifier) }
        defaults.set(["model": savedModel, "language": "en", "vocabulary": "Core Audio",
                      "correctionModel": "omni", "gpu": false], forKey: "dictation.settings")

        let settings = DictationSettings(defaults: defaults)
        #expect(settings.model == .qwen)
        #expect(settings.language == .english)
        #expect(settings.vocabulary == "Core Audio")
        #expect(settings.correctionModel == .omni)
    }
}
