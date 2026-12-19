import AVFoundation
import Foundation
import Photos
import PesoFotosCore

/// Throughput of one concurrency level of the probe.
nonisolated struct ConcurrencySample: Sendable, Identifiable, Equatable {
    let level: Int
    let itemCount: Int
    let seconds: Double

    var id: Int { level }

    var itemsPerSecond: Double {
        seconds > 0 ? Double(itemCount) / seconds : 0
    }
}

/// Where a cold scan spends its time, measured on a sample of the real library.
nonisolated struct ScanDiagnosticsReport: Sendable, Equatable {
    var device = ""
    var systemVersion = ""
    var metadataFastPath = false

    var libraryCount = 0
    var videoCount = 0
    var photoCount = 0
    var cachedRecordCount = 0
    var cacheLoadSeconds = 0.0
    var enumerationSeconds = 0.0

    /// Serial sample: average milliseconds per element for each step of a measurement.
    var sampleCount = 0
    var resourceCount = 0
    var assetLookupMs = 0.0
    var resourceListMs = 0.0
    var typeInfoMs = 0.0
    var metadataMs = 0.0

    /// Resources without usable metadata, which fall back to streaming every byte.
    var slowResourceCount = 0
    var slowSampleCount = 0
    var slowAverageMs: Double?

    /// Videos above the ProRes bitrate floor, which are opened with AVFoundation.
    var sampledVideoCount = 0
    var proResCandidateCount = 0
    var avSampleCount = 0
    var avAverageMs: Double?

    var cacheWriteMsPerRecord = 0.0
    var concurrency: [ConcurrencySample] = []
    var totalSeconds = 0.0

    var perAssetMs: Double {
        assetLookupMs + resourceListMs + typeInfoMs + metadataMs
    }

    var bestConcurrency: ConcurrencySample? {
        concurrency.max { $0.itemsPerSecond < $1.itemsPerSecond }
    }

    /// Plain-language findings, most important first.
    var conclusions: [String] {
        var lines: [String] = []

        if !metadataFastPath {
            lines.append("Este iOS no da el tamaño por metadatos: todo se mide leyendo bytes, que es lo más lento.")
        }

        let steps: [(name: String, ms: Double)] = [
            ("pedirle a iOS la lista de archivos de cada elemento", resourceListMs),
            ("leer tamaño y disponibilidad (metadatos)", metadataMs),
            ("identificar el tipo de cada archivo", typeInfoMs),
            ("buscar el elemento", assetLookupMs),
        ]
        if perAssetMs > 0, let slowest = steps.max(by: { $0.ms < $1.ms }) {
            let share = Int((slowest.ms / perAssetMs * 100).rounded())
            lines.append(
                "Lo más lento por elemento: \(slowest.name) (\(Self.decimal(slowest.ms, 2)) ms de \(Self.decimal(perAssetMs, 2)) ms, \(share)%)."
            )
        }

        if let single = concurrency.first(where: { $0.level == 1 }), single.itemsPerSecond > 0,
           let best = bestConcurrency {
            let gain = best.itemsPerSecond / single.itemsPerSecond
            if gain >= 2 {
                lines.append(
                    "iOS sí escala: con \(best.level) a la vez va \(Self.decimal(gain, 1))x más rápido que de uno en uno. Subir la concurrencia ayudaría."
                )
            } else {
                lines.append(
                    "iOS casi no escala (como mucho \(Self.decimal(gain, 1))x con \(best.level) a la vez): hay que hacer menos consultas por elemento, no más a la vez."
                )
            }
        }

        if slowResourceCount > 0, resourceCount > 0 {
            let percent = Double(slowResourceCount) / Double(resourceCount) * 100
            var line = "\(Self.decimal(percent, 1))% de los archivos no traen tamaño en los metadatos y se leen byte a byte"
            if let slowAverageMs {
                line += " (~\(Self.decimal(slowAverageMs, 0)) ms cada uno)"
            }
            lines.append(line + ".")
        }

        if proResCandidateCount > 0, sampledVideoCount > 0 {
            var line = "\(proResCandidateCount) de \(sampledVideoCount) videos de la muestra superan 40 Mbps y se abren con AVFoundation"
            if let avAverageMs {
                line += " (~\(Self.decimal(avAverageMs, 0)) ms cada uno)"
            }
            lines.append(line + ".")
        }

        if let best = bestConcurrency, best.itemsPerSecond > 0, libraryCount > 0 {
            let estimate = enumerationSeconds + Double(libraryCount) / best.itemsPerSecond
            lines.append(
                "Estimación desde cero con \(best.level) a la vez: ~\(Self.decimal(estimate, 0)) s para \(libraryCount) elementos."
            )
        }

        return lines
    }

    /// Copyable report for sharing the numbers.
    var text: String {
        var lines: [String] = ["Diagnóstico de PesoFotos"]
        lines.append("Dispositivo: \(device) · \(systemVersion)")
        lines.append("Metadatos rápidos: \(metadataFastPath ? "sí" : "no")")
        lines.append("")
        lines.append("Conclusiones:")
        lines.append(contentsOf: conclusions.map { "- \($0)" })
        lines.append("")
        lines.append("Fototeca: \(libraryCount) elementos (\(videoCount) videos, \(photoCount) fotos)")
        lines.append("Leer caché: \(Self.decimal(cacheLoadSeconds, 2)) s (\(cachedRecordCount) registros)")
        lines.append("Recorrer fototeca: \(Self.decimal(enumerationSeconds, 2)) s")
        lines.append("")
        lines.append("Por elemento, en serie (muestra de \(sampleCount), \(resourceCount) archivos):")
        lines.append("- Lista de archivos (assetResources): \(Self.decimal(resourceListMs, 3)) ms")
        lines.append("- Metadatos (fileSize/locallyAvailable): \(Self.decimal(metadataMs, 3)) ms")
        lines.append("- Tipos de archivo (UTType): \(Self.decimal(typeInfoMs, 3)) ms")
        lines.append("- Buscar elemento: \(Self.decimal(assetLookupMs, 3)) ms")
        lines.append("- Total: \(Self.decimal(perAssetMs, 3)) ms")
        lines.append("Archivos al método lento: \(slowResourceCount)" + (slowAverageMs.map { " (~\(Self.decimal($0, 1)) ms c/u)" } ?? ""))
        lines.append("Videos abiertos con AVFoundation: \(proResCandidateCount) de \(sampledVideoCount)" + (avAverageMs.map { " (~\(Self.decimal($0, 1)) ms c/u)" } ?? ""))
        lines.append("Escribir caché: \(Self.decimal(cacheWriteMsPerRecord, 3)) ms por registro")
        lines.append("")
        lines.append("Peticiones a la vez:")
        for sample in concurrency {
            lines.append("- \(sample.level): \(Self.decimal(sample.itemsPerSecond, 0)) por segundo (\(sample.itemCount) en \(Self.decimal(sample.seconds, 2)) s)")
        }
        lines.append("")
        lines.append("Duración del diagnóstico: \(Self.decimal(totalSeconds, 1)) s")
        return lines.joined(separator: "\n")
    }

    static func decimal(_ value: Double, _ digits: Int) -> String {
        guard value.isFinite else { return "–" }
        return String(format: "%.\(digits)f", value)
    }
}

nonisolated enum ScanDiagnosticsEvent: Sendable {
    case step(String)
    case finished(ScanDiagnosticsReport)
}

/// Measures, without touching the real cache or the results on screen, how long each step of a cold
/// scan takes on this device, and whether iOS serves more PhotoKit requests at once.
nonisolated final class ScanDiagnosticsRunner: Sendable {
    private let adapter: PhotoKitLibraryAdapter
    private let measurer: PhotoKitSizeMeasurer
    private let cache: any AssetScanCaching

    static let detailSampleSize = 600
    static let probeSliceSize = 250
    static let probeLevels = [1, 4, 8, 16]
    private static let slowPathSampleLimit = 5
    private static let avSampleLimit = 8

    init(adapter: PhotoKitLibraryAdapter, measurer: PhotoKitSizeMeasurer, cache: any AssetScanCaching) {
        self.adapter = adapter
        self.measurer = measurer
        self.cache = cache
    }

    func run() -> AsyncStream<ScanDiagnosticsEvent> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .userInitiated) { [self] in
                let report = await self.collect { message in
                    continuation.yield(.step(message))
                }
                if !Task.isCancelled {
                    continuation.yield(.finished(report))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                task.cancel()
            }
        }
    }

    private func collect(step: @Sendable (String) -> Void) async -> ScanDiagnosticsReport {
        let clock = ContinuousClock()
        let overallStart = clock.now
        var report = ScanDiagnosticsReport()
        report.device = Self.deviceModel()
        report.systemVersion = ProcessInfo.processInfo.operatingSystemVersionString
        report.metadataFastPath = PhotoKitSizeMeasurer.usesMetadataFastPath

        step("Leyendo la caché…")
        var start = clock.now
        let cachedRecords = (try? await cache.loadAll()) ?? [:]
        report.cacheLoadSeconds = Self.seconds(start.duration(to: clock.now))
        report.cachedRecordCount = cachedRecords.count

        step("Recorriendo la fototeca…")
        start = clock.now
        let descriptors = (try? await adapter.fetchAssetDescriptors()) ?? []
        report.enumerationSeconds = Self.seconds(start.duration(to: clock.now))
        report.libraryCount = descriptors.count
        report.videoCount = descriptors.reduce(0) { $0 + ($1.mediaKind == .video ? 1 : 0) }
        report.photoCount = report.libraryCount - report.videoCount

        guard !descriptors.isEmpty, !Task.isCancelled else {
            report.totalSeconds = Self.seconds(overallStart.duration(to: clock.now))
            return report
        }

        // Fixed-seed shuffle: a representative, repeatable mix of photos, videos, local and iCloud items.
        var generator = SeededGenerator(seed: 0x5EED_F070)
        let shuffled = descriptors.shuffled(using: &generator)
        let detailSample = Array(shuffled.prefix(Self.detailSampleSize))
        var remaining = shuffled.dropFirst(detailSample.count)

        step("Cronometrando \(detailSample.count) elementos uno por uno…")
        await measureSteps(of: detailSample, into: &report)

        for level in Self.probeLevels {
            if Task.isCancelled { break }
            let slice = Array(remaining.prefix(Self.probeSliceSize))
            remaining = remaining.dropFirst(slice.count)
            guard !slice.isEmpty else { break }

            step("Probando \(level) a la vez…")
            start = clock.now
            await Self.measureAll(slice, concurrency: level, measurer: measurer)
            report.concurrency.append(
                ConcurrencySample(level: level, itemCount: slice.count, seconds: Self.seconds(start.duration(to: clock.now)))
            )
        }

        if !Task.isCancelled {
            step("Probando la escritura de la caché…")
            report.cacheWriteMsPerRecord = await Self.cacheWriteCost()
        }

        report.totalSeconds = Self.seconds(overallStart.duration(to: clock.now))
        return report
    }

    /// Times every step of a measurement, one element at a time, so the costs don't overlap.
    private func measureSteps(of sample: [RawAssetDescriptor], into report: inout ScanDiagnosticsReport) async {
        let clock = ContinuousClock()
        var lookupMs = 0.0
        var listMs = 0.0
        var typesMs = 0.0
        var metadataMs = 0.0
        var measured = 0
        var resourceCount = 0
        var slowCount = 0
        var slowSamples: [SendableBox<PHAssetResource>] = []
        var videoCount = 0
        var proResCandidates = 0
        var avSamples: [SendableBox<PHAsset>] = []

        for descriptor in sample {
            if Task.isCancelled { break }

            var start = clock.now
            guard let asset = adapter.asset(for: descriptor.id) else { continue }
            lookupMs += Self.milliseconds(start.duration(to: clock.now))

            start = clock.now
            let resources = PhotoKitSizeMeasurer.fetchResources(for: asset)
            listMs += Self.milliseconds(start.duration(to: clock.now))

            start = clock.now
            _ = PhotoKitSizeMeasurer.makeResourceDescriptors(from: resources)
            typesMs += Self.milliseconds(start.duration(to: clock.now))

            start = clock.now
            var localVideoBytes: Int64?
            for boxedResource in resources {
                guard let breakdown = PhotoKitSizeMeasurer.metadataBreakdown(for: boxedResource.value) else {
                    slowCount += 1
                    if slowSamples.count < Self.slowPathSampleLimit {
                        slowSamples.append(boxedResource)
                    }
                    continue
                }
                if boxedResource.value.type == .video, breakdown.availability == .local {
                    localVideoBytes = breakdown.localBytes
                }
            }
            metadataMs += Self.milliseconds(start.duration(to: clock.now))

            measured += 1
            resourceCount += resources.count

            if descriptor.mediaKind == .video {
                videoCount += 1
                if let bytes = localVideoBytes,
                   PhotoKitSizeMeasurer.mightBeProRes(bytes: bytes, duration: descriptor.duration) {
                    proResCandidates += 1
                    if avSamples.count < Self.avSampleLimit {
                        avSamples.append(SendableBox(value: asset))
                    }
                }
            }
        }

        let divisor = Double(max(1, measured))
        report.sampleCount = measured
        report.resourceCount = resourceCount
        report.assetLookupMs = lookupMs / divisor
        report.resourceListMs = listMs / divisor
        report.typeInfoMs = typesMs / divisor
        report.metadataMs = metadataMs / divisor
        report.slowResourceCount = slowCount
        report.sampledVideoCount = videoCount
        report.proResCandidateCount = proResCandidates

        if !slowSamples.isEmpty, !Task.isCancelled {
            var totalMs = 0.0
            for boxedResource in slowSamples {
                let start = clock.now
                _ = await measurer.measureResourceStreamBytes(boxedResource)
                totalMs += Self.milliseconds(start.duration(to: clock.now))
            }
            report.slowSampleCount = slowSamples.count
            report.slowAverageMs = totalMs / Double(slowSamples.count)
        }

        if !avSamples.isEmpty, !Task.isCancelled {
            var totalMs = 0.0
            for boxedAsset in avSamples {
                let start = clock.now
                if case .urlAsset(let boxedURLAsset) = await measurer.requestOriginalAVURLAsset(for: boxedAsset.value) {
                    _ = await PhotoKitSizeMeasurer.inspectVideoCodec(in: boxedURLAsset.value)
                }
                totalMs += Self.milliseconds(start.duration(to: clock.now))
            }
            report.avSampleCount = avSamples.count
            report.avAverageMs = totalMs / Double(avSamples.count)
        }
    }

    /// Full measurements, exactly like the scan, with at most `concurrency` in flight.
    private static func measureAll(
        _ descriptors: [RawAssetDescriptor],
        concurrency: Int,
        measurer: PhotoKitSizeMeasurer
    ) async {
        await withTaskGroup(of: Void.self) { group in
            var iterator = descriptors.makeIterator()
            var inFlight = 0
            while inFlight < concurrency, let descriptor = iterator.next() {
                inFlight += 1
                group.addTask {
                    _ = await measurer.measure(descriptor: descriptor)
                }
            }
            while await group.next() != nil {
                if Task.isCancelled {
                    group.cancelAll()
                    continue
                }
                if let descriptor = iterator.next() {
                    group.addTask {
                        _ = await measurer.measure(descriptor: descriptor)
                    }
                }
            }
        }
    }

    /// Writes 500 realistic records to a throwaway database (the real cache is never touched).
    private static func cacheWriteCost() async -> Double {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("pesofotos-diagnostics-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        guard let scratch = try? SQLiteScanCacheActor(
            databaseURL: directory.appendingPathComponent("bench.sqlite", isDirectory: false)
        ) else {
            return 0
        }

        let measuredAt = Date()
        let records: [CachedAssetRecord] = (0..<500).map { index in
            let id = "diagnostics-\(index)"
            let item = MediaAssetItem(
                id: id,
                mediaKind: index.isMultiple(of: 10) ? .video : .photo,
                categories: [.all, .photos],
                localBytes: Int64(1_000_000 + index),
                availability: .local,
                sizeMethod: .resourceMetadataFileSize,
                measuredAt: measuredAt,
                resourceBreakdown: [
                    ResourceSizeBreakdown(
                        typeLabel: "Foto",
                        filename: "IMG_\(index).HEIC",
                        utIdentifier: "public.heic",
                        localBytes: 900_000,
                        availability: .local,
                        method: .resourceMetadataFileSize
                    ),
                    ResourceSizeBreakdown(
                        typeLabel: "Video emparejado",
                        filename: "IMG_\(index).MOV",
                        utIdentifier: "com.apple.quicktime-movie",
                        localBytes: 100_000,
                        availability: .local,
                        method: .resourceMetadataFileSize
                    ),
                ],
                creationDate: measuredAt,
                modificationDate: measuredAt,
                pixelWidth: 4032,
                pixelHeight: 3024,
                filename: "IMG_\(index).HEIC"
            )
            return CachedAssetRecord(
                id: id,
                modificationDate: measuredAt,
                resourceSignature: "v2|photo|4032x3024|0|0|1|0",
                measuredAt: measuredAt,
                item: item,
                availability: .local
            )
        }

        let clock = ContinuousClock()
        let start = clock.now
        try? await scratch.upsert(records)
        return milliseconds(start.duration(to: clock.now)) / Double(records.count)
    }

    private static func deviceModel() -> String {
        var systemInfo = utsname()
        uname(&systemInfo)
        return withUnsafeBytes(of: &systemInfo.machine) { buffer in
            String(decoding: buffer.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
    }

    private static func seconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
    }

    private static func milliseconds(_ duration: Duration) -> Double {
        seconds(duration) * 1_000
    }
}

/// SplitMix64: deterministic shuffles so two diagnostic runs sample the same items.
nonisolated struct SeededGenerator: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) {
        state = seed
    }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var mixed = state
        mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
        mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
        return mixed ^ (mixed >> 31)
    }
}
