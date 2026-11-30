import ArgumentParser
import Foundation
import MVFoundation
import MVServices

/// 测量 `CoreServices.make` 组合根初始化延迟（红线 200 ms）。
struct ServicesCommand: AsyncParsableCommand {
    static let configuration = CommandConfiguration(commandName: "services", abstract: "测量组合根 CoreServices.make 启动与关停延迟（红线 200 ms）。")

    @Option(help: "测量次数。") var attempts = 3
    @Option(name: .shortAndLong, help: "JSON 输出路径。") var output: String?

    struct Result: Encodable {
        var finishedAt: Date
        var attempts: Int
        var createMilliseconds: Summary?
        var fastestMilliseconds: Double
        var limitMilliseconds: Double
        var passed: Bool
    }

    func validate() throws {
        guard attempts > 0 else { throw ValidationError("attempts 必须大于 0。") }
    }

    func run() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "mvbench-services-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let configuration = CoreConfiguration(
            supportDirectory: root.appending(path: "support", directoryHint: .isDirectory),
            cacheDirectory: root.appending(path: "cache", directoryHint: .isDirectory),
            browseBounds: PixelSize(width: 2560, height: 1600)
        )
        var samples: [Double] = []
        samples.reserveCapacity(attempts)
        for _ in 0..<attempts {
            let start = ContinuousClock.now
            let services = try await CoreServices.make(configuration: configuration)
            samples.append(start.duration(to: .now).milliseconds)
            await services.shutdown()
        }
        let fastest = samples.min() ?? .infinity
        let limit = 200.0
        let summary = Summary(samples)
        progress(String(format: "CoreServices.make 最快 %.2f ms，P50 %.2f ms（红线 %.0f ms）", fastest, summary?.p50 ?? 0, limit))
        try JSONReport.write(
            Result(finishedAt: Date(), attempts: attempts, createMilliseconds: summary, fastestMilliseconds: fastest, limitMilliseconds: limit, passed: fastest <= limit),
            to: output
        )
    }
}
