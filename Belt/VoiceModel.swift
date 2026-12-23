import CryptoKit
import Foundation
import OnnxRuntimeBindings
import BeltCore

/// SCNet, the network that pulls a voice out of a mix. 13 MB, MIT licence
/// (starrytong/SCNet, ONNX build by audiojs). Fetched once, checked against
/// a pinned hash, then everything runs on the phone.
enum VoiceModel {
    private static let source = URL(string:
        "https://huggingface.co/audiojs/scnet/resolve/e71bcdb42bce1d62b7fae25ba90fcbcf90f73f46/scnet.int8.onnx")!
    private static let sha256 = "98228931494151762a1c4ab1ec7899a894b1f81fd4a509921a9d2f9bacc50845"

    private static var file: URL {
        URL.applicationSupportDirectory.appending(path: "scnet-\(sha256.prefix(8)).onnx")
    }

    static var isReady: Bool { FileManager.default.fileExists(atPath: file.path) }

    static func fetchIfNeeded() async throws {
        guard !isReady else { return }
        let data: Data, response: URLResponse
        do { (data, response) = try await URLSession.shared.data(from: source) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw Failure(message: "Couldn't download the voice model (13 MB, once only). Check your connection and try again.")
        }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else {
            throw Failure(message: "The voice model's server said no. Try again later.")
        }
        let got = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard got == sha256 else {
            throw Failure(message: "The voice model that arrived isn't the one Belt expects, so it wasn't used.")
        }
        try FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try data.write(to: file, options: .atomic)
    }

    /// Loads the network. Keep the result only as long as it's needed: it
    /// holds a lot of memory.
    static func load() throws -> Separator.Network {
        let env = try ORTEnv(loggingLevel: .warning)
        let options = try ORTSessionOptions()
        // The performance cores. More threads would wait on the slow ones.
        try options.setIntraOpNumThreads(2)
        let session = try ORTSession(env: env, modelPath: file.path, sessionOptions: options)
        let input = try session.inputNames().first ?? "mix_spec"
        let output = try session.outputNames().first ?? "stems_spec"
        let shape = Separator.inputShape.map { NSNumber(value: $0) }

        // Give working memory back after each segment: iOS kills apps that
        // hold too much.
        let run = try ORTRunOptions()
        try run.addConfigEntry(withKey: "memory.enable_memory_arena_shrinkage", value: "cpu:0")

        return { spectrum in
            try autoreleasepool {
                _ = env  // the session needs it alive
                let bytes = spectrum.withUnsafeBytes { NSMutableData(bytes: $0.baseAddress!, length: $0.count) }
                let x = try ORTValue(tensorData: bytes, elementType: .float, shape: shape)
                let result = try session.run(withInputs: [input: x], outputNames: [output], runOptions: run)
                guard let y = result[output] else { throw Separator.Mismatch() }
                let data = try y.tensorData() as Data
                return data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            }
        }
    }
}
