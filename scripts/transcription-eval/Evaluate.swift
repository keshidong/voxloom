import Foundation
import SpeechFoundation
import SpeechInput

@main
enum TranscriptionEvaluation {
    static func main() async {
        let arguments = CommandLine.arguments
        let modes = ["asr", "correction", "correction-dataset", "context-asr", "context-review"]
        guard arguments.count >= 5, modes.contains(arguments[1]),
              arguments.count == 5 || arguments[1] == "asr" else {
            FileHandle.standardError.write(Data("Usage: transcription-eval \(modes.joined(separator: "|")) INPUT RESOURCES OUTPUT.json [ASR_MODEL ...]\n".utf8))
            exit(2)
        }
        let input = URL(fileURLWithPath: arguments[2])
        let resources = URL(fileURLWithPath: arguments[3], isDirectory: true)
        let output = URL(fileURLWithPath: arguments[4])
        do {
            guard input.resolvingSymlinksInPath() != output.resolvingSymlinksInPath() else {
                throw EvaluationError.sameInputAndOutput
            }
            let failures: Int
            switch arguments[1] {
            case "asr":
                let requested = arguments.dropFirst(5)
                let models = requested.isEmpty ? ASRModel.defaults : requested.compactMap(ASRModel.init(rawValue:))
                if !requested.isEmpty, models.count != requested.count || Set(models).count != models.count {
                    throw EvaluationError.invalidModels
                }
                failures = try await ASRRun(resources: resources).evaluate(manifestAt: input, output: output, models: models)
            case "correction-dataset":
                failures = try await CorrectionRun(resources: resources).evaluate(datasetAt: input, output: output)
            case "context-asr", "context-review":
                failures = try await ContextRun(resources: resources, review: arguments[1] == "context-review")
                    .evaluate(manifestAt: input, output: output)
            default:
                failures = try await CorrectionRun(resources: resources).evaluate(asrReportAt: input, output: output)
            }
            if failures > 0 { exit(1) }
        } catch {
            FileHandle.standardError.write(Data("Evaluation failed: \(failureName(error))\n".utf8))
            exit(1)
        }
    }
}

enum EvaluationError: Error {
    case invalidModels
    case invalidManifest
    case incompleteASRInput
    case contextWarmupFailed(String)
    case sameInputAndOutput
}

func failureName(_ error: any Error) -> String {
    switch error {
    case let error as RecognitionError: String(describing: error)
    case let error as CorrectionError: String(describing: error)
    case let error as EvaluationError: String(describing: error)
    default: String(describing: type(of: error))
    }
}

func elapsedSeconds(since start: ContinuousClock.Instant) -> Double {
    let parts = start.duration(to: .now).components
    return Double(parts.seconds) + Double(parts.attoseconds) / 1e18
}

func saveReport(_ report: some Encodable, at output: URL) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let directory = output.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    try (encoder.encode(report) + Data([10])).write(to: output, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: output.path)
}
