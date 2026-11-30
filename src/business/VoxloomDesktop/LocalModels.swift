import Foundation
import SpeechFoundation
import SpeechInput

struct LocalModels {
    static let qwenVoiceActivityGroup = "qwenVoiceActivity"
    let root: URL
    let downloads: ModelDownloads?
    let omniServer: QwenOmniServer?

    init(root: URL, downloadDirectory: URL? = nil) {
        self.root = root
        let executable = root.appending(path: "llama-server")
        omniServer = FileManager.default.isExecutableFile(atPath: executable.path) ? QwenOmniServer(executable: executable) : nil
        if let downloadDirectory,
           let manifest = try? Data(contentsOf: root.appending(path: "model-downloads.json")),
           let assets = try? JSONDecoder().decode([String: [ModelDownloads.Asset]].self, from: manifest) {
            downloads = ModelDownloads(root: downloadDirectory, assets: assets)
        } else {
            downloads = nil
        }
    }

    var recognitionModels: [RecognitionModel] {
        RecognitionModel.allCases.filter { model in
            model == .qwen || downloads?.assets[model.rawValue]?.isEmpty == false
        }
    }

    func canRecognize(_ model: RecognitionModel) -> Bool {
        downloads?.isInstalled(model.rawValue) ?? (model == .qwen)
    }

    func modelForDictation(requested: RecognitionModel, keeping current: RecognitionModel) -> RecognitionModel {
        if canRecognize(requested) { return requested }
        return canRecognize(current) ? current : .qwen
    }

    func recognizer(for settings: DictationSettings) -> any SpeechRecognizer {
        QwenASRRecognizer(configuration: .init(executable: file("qwen-asr-runtime/qwen-asr"),
            model: weightFile(settings.model.weightsDirectory, group: settings.model.rawValue),
            voiceActivity: .init(executable: file("vad-speech-segments"),
                model: weightFile("ggml-silero-v5.1.2.bin", group: Self.qwenVoiceActivityGroup),
                workerExecutable: file("voxloom-vad")),
            engine: settings.model == .fireRedAED ? .fireRedAED : .qwen))
    }

    var supportsOmni: Bool {
        guard let group = DictationCorrectionModel.omni.downloadGroup, downloads?.assets[group]?.isEmpty == false else { return false }
        return FileManager.default.isExecutableFile(atPath: file("llama-mtmd-cli").path)
    }

    func audioReviewer(for settings: DictationSettings,
                       onApplicationContextSubmitted: (@Sendable (String) async -> Void)? = nil) -> (any AudioReviewing)? {
        guard settings.correctionModel == .omni, let group = settings.correctionModel.downloadGroup,
              supportsOmni, downloads?.isInstalled(group) == true else { return nil }
        let resources = omniResources(group: group)
        return QwenOmniAudioReviewer(configuration: .init(executable: file("llama-mtmd-cli"),
            model: resources.weights, projector: resources.projector),
            server: omniServer, appContextLog: omniAppContextLog, onApplicationContextSubmitted: onApplicationContextSubmitted)
    }

    func vocabularyExtractor(for settings: DictationSettings) -> DictationVocabularyMemory.Extract? {
        guard settings.learnsVocabulary, let group = settings.omniDownloadGroup,
              let omniServer, downloads?.isInstalled(group) == true else { return nil }
        let resources = omniResources(group: group)
        let extractor = QwenOmniVocabularyExtractor(server: omniServer, weights: resources.weights,
                                                     projector: resources.projector)
        return extractor.extractWhenIdle
    }

    private func omniResources(group: String) -> (weights: URL, projector: URL) {
        (weightFile("Qwen3-Omni-30B-A3B-Instruct-Q4_K_M.gguf", group: group),
         weightFile("mmproj-Qwen3-Omni-30B-A3B-Instruct-Q8_0.gguf", group: group))
    }

    private var omniAppContextLog: URL? {
        #if DEBUG
        let bundleID = Bundle.main.bundleIdentifier ?? "dev.voxloom.app.debug"
        return FileManager.default.homeDirectoryForCurrentUser.appending(path: "Library/Logs", directoryHint: .isDirectory)
            .appending(path: bundleID, directoryHint: .isDirectory).appending(path: "omni-app-context.json")
        #else
        return nil
        #endif
    }

    func voiceIsolator() -> VoiceIsolator? {
        let executable = file("voice-isolation-runtime/voice-isolation")
        guard FileManager.default.isExecutableFile(atPath: executable.path) else { return nil }
        return VoiceIsolator(executable: executable, weightsDirectory: downloads?.directory(for: "voiceIsolation"))
    }

    private func weightFile(_ name: String, group: String) -> URL {
        downloads?.directory(for: group).appending(path: name) ?? file(name)
    }

    private func file(_ name: String) -> URL { root.appendingPathComponent(name) }
}
