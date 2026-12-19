import AVFoundation
import Foundation
import ObjectiveC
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

/// Extra time that reading one `PHAsset` property adds while walking the library.
nonisolated struct DiagnosticPropertyCost: Sendable, Identifiable, Equatable {
    let name: String
    /// Milliseconds per 1,000 assets on top of the base cost of creating them.
    let msPerThousand: Double

    var id: String { name }
}

nonisolated struct DiagnosticValueBucket: Sendable, Equatable {
    let value: String
    let count: Int
    let cloudOnly: Int
}

/// What an undocumented `PHAsset` property returns on a sample, and whether it predicts
/// iCloud-only items or the original file size without asking Photos for the resource list.
nonisolated struct DiagnosticKeyProbe: Sendable, Identifiable, Equatable {
    let key: String
    let readCount: Int
    let msPerAsset: Double
    let distinctValues: Int
    let buckets: [DiagnosticValueBucket]
    /// Share of the sample whose value alone tells local from iCloud-only (nil with too many values).
    let cloudPurity: Double?
    let sizeCompared: Int
    let sizeMatches: Int

    var id: String { key }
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

    /// Walking the library, property by property.
    var fetchQuerySeconds = 0.0
    var propertySliceSize = 0
    var baseMsPerThousand = 0.0
    var propertyCosts: [DiagnosticPropertyCost] = []

    /// Serial sample: average milliseconds per element for each step of a measurement.
    var sampleCount = 0
    var resourceCount = 0
    var assetLookupMs = 0.0
    var resourceListMs = 0.0
    var typeInfoMs = 0.0
    var metadataMs = 0.0

    /// Sample elements whose original availability is known, and how many are iCloud-only.
    var sampleEntries = 0
    var sampleCloudOnly = 0
    var localResourceMs: Double?
    var cloudResourceMs: Double?

    /// Resource-list cost when walking the library in its own order versus at random.
    var sequentialResourceMs: Double?
    var randomResourceMs: Double?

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
    var keyProbes: [DiagnosticKeyProbe] = []
    var runtimeNotes: [String] = []
    var totalSeconds = 0.0

    var perAssetMs: Double {
        assetLookupMs + resourceListMs + typeInfoMs + metadataMs
    }

    var bestConcurrency: ConcurrencySample? {
        concurrency.max { $0.itemsPerSecond < $1.itemsPerSecond }
    }

    var cloudOnlyShare: Double? {
        sampleEntries > 0 ? Double(sampleCloudOnly) / Double(sampleEntries) : nil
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

        if let worst = propertyCosts.max(by: { $0.msPerThousand < $1.msPerThousand }),
           worst.msPerThousand >= 100, libraryCount > 0 {
            let perAsset = worst.msPerThousand / 1_000
            let total = perAsset * Double(libraryCount) / 1_000
            lines.append(
                "Al recorrer la fototeca, leer «\(worst.name)» cuesta \(Self.decimal(perAsset, 2)) ms por elemento (~\(Self.decimal(total, 0)) s en tu fototeca)."
            )
        } else if propertySliceSize > 0, enumerationSeconds >= 5 {
            lines.append(
                "Recorrer la fototeca tarda \(Self.decimal(enumerationSeconds, 1)) s y ninguna propiedad destaca: el coste es crear cada elemento (\(Self.decimal(baseMsPerThousand / 1_000, 2)) ms)."
            )
        }

        if let sequential = sequentialResourceMs, let random = randomResourceMs, sequential > 0 {
            let ratio = random / sequential
            if ratio >= 1.5 {
                lines.append(
                    "Pedir la lista de archivos en el orden de la fototeca es \(Self.decimal(ratio, 1))x más rápido que al azar (\(Self.decimal(sequential, 2)) frente a \(Self.decimal(random, 2)) ms): conviene escanear en ese orden."
                )
            } else {
                lines.append(
                    "El orden no cambia el coste de la lista de archivos (\(Self.decimal(sequential, 2)) ms en orden, \(Self.decimal(random, 2)) ms al azar)."
                )
            }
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

        if let share = cloudOnlyShare, sampleCloudOnly > 0, sampleCloudOnly < sampleEntries {
            let predictors = keyProbes.filter { ($0.cloudPurity ?? 0) >= 0.98 && $0.distinctValues >= 2 }
            if let best = predictors.min(by: { $0.msPerAsset < $1.msPerAsset }) {
                lines.append(
                    "«\(best.key)» distingue lo que está solo en iCloud (acierta el \(Self.decimal((best.cloudPurity ?? 0) * 100, 0))% de la muestra, \(Self.decimal(best.msPerAsset, 3)) ms por elemento): así se podría evitar la consulta lenta en ~\(Self.decimal(share * 100, 0))% de tu fototeca."
                )
            } else if !keyProbes.isEmpty {
                lines.append(
                    "Ninguna de las \(keyProbes.count) propiedades internas probadas distingue lo que está solo en iCloud (\(Self.decimal(share * 100, 0))% de la muestra)."
                )
            }
        }

        if let sizeKey = keyProbes.first(where: { $0.sizeCompared >= 20 && Double($0.sizeMatches) >= 0.9 * Double($0.sizeCompared) }) {
            lines.append(
                "«\(sizeKey.key)» da el tamaño del archivo original sin pedir la lista de archivos (coincide en \(sizeKey.sizeMatches) de \(sizeKey.sizeCompared))."
            )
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

        if propertySliceSize > 0 {
            lines.append("")
            lines.append("Recorrer, por cada 1000 elementos (tramos de \(propertySliceSize), consulta inicial \(Self.decimal(fetchQuerySeconds, 2)) s):")
            lines.append("- base (crear elementos): \(Self.decimal(baseMsPerThousand, 0)) ms")
            for cost in propertyCosts {
                lines.append("- \(cost.name): +\(Self.decimal(cost.msPerThousand, 0)) ms")
            }
        }

        lines.append("")
        lines.append("Por elemento, en serie (muestra de \(sampleCount), \(resourceCount) archivos):")
        lines.append("- Lista de archivos (assetResources): \(Self.decimal(resourceListMs, 3)) ms")
        lines.append("- Metadatos (fileSize/locallyAvailable): \(Self.decimal(metadataMs, 3)) ms")
        lines.append("- Tipos de archivo (UTType): \(Self.decimal(typeInfoMs, 3)) ms")
        lines.append("- Buscar elemento: \(Self.decimal(assetLookupMs, 3)) ms")
        lines.append("- Total: \(Self.decimal(perAssetMs, 3)) ms")
        if let localResourceMs, let cloudResourceMs {
            lines.append("- Lista de archivos: \(Self.decimal(localResourceMs, 3)) ms locales, \(Self.decimal(cloudResourceMs, 3)) ms solo iCloud (\(sampleCloudOnly) de \(sampleEntries) solo iCloud)")
        }
        if let sequentialResourceMs, let randomResourceMs {
            lines.append("- Lista de archivos según el orden: \(Self.decimal(sequentialResourceMs, 3)) ms en orden, \(Self.decimal(randomResourceMs, 3)) ms al azar")
        }
        lines.append("Archivos al método lento: \(slowResourceCount)" + (slowAverageMs.map { " (~\(Self.decimal($0, 1)) ms c/u)" } ?? ""))
        lines.append("Videos abiertos con AVFoundation: \(proResCandidateCount) de \(sampledVideoCount)" + (avAverageMs.map { " (~\(Self.decimal($0, 1)) ms c/u)" } ?? ""))
        lines.append("Escribir caché: \(Self.decimal(cacheWriteMsPerRecord, 3)) ms por registro")
        lines.append("")
        lines.append("Peticiones a la vez:")
        for sample in concurrency {
            lines.append("- \(sample.level): \(Self.decimal(sample.itemsPerSecond, 0)) por segundo (\(sample.itemCount) en \(Self.decimal(sample.seconds, 2)) s)")
        }

        if !keyProbes.isEmpty {
            lines.append("")
            lines.append("Propiedades internas de PHAsset (valor×cantidad, de ellos solo iCloud):")
            for probe in keyProbes {
                var line = "- \(probe.key): \(Self.decimal(probe.msPerAsset, 3)) ms · \(probe.distinctValues) valores"
                if probe.distinctValues <= 10 {
                    let values = probe.buckets.map { "\($0.value)×\($0.count) (iCloud \($0.cloudOnly))" }
                    line += ": " + values.joined(separator: ", ")
                }
                if let purity = probe.cloudPurity {
                    line += " · acierta iCloud \(Self.decimal(purity * 100, 0))%"
                }
                if probe.sizeCompared > 0 {
                    line += " · tamaño coincide \(probe.sizeMatches) de \(probe.sizeCompared)"
                }
                lines.append(line)
            }
        }

        if !runtimeNotes.isEmpty {
            lines.append("")
            lines.append("API internas de Fotos:")
            lines.append(contentsOf: runtimeNotes.map { "- \($0)" })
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

/// A measured element of the serial sample, kept for the internal-property probes.
private nonisolated struct DiagnosticSampleEntry {
    let asset: PHAsset
    let isCloudOnly: Bool
    let primaryBytes: Int64?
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
    private static let orderSampleSize = 250
    private static let keyProbeSampleSize = 300
    private static let maxKeyProbes = 32
    private static let slowPathSampleLimit = 5
    private static let avSampleLimit = 8

    /// Undocumented `PHAsset` accessors worth trying even when not declared as properties.
    private static let curatedKeys = [
        "cloudPlaceholderKind", "isCloudPlaceholder", "cloudLocalState", "localResourcesState",
        "isLocallyAvailable", "locallyAvailable", "originalFilesize", "originalFileSize", "fileSize",
        "deferredProcessingNeeded", "uniformTypeIdentifier", "kind", "kindSubtype", "savedAssetType",
        "originalMetadataProperties.originalFilesize", "originalMetadataProperties.originalFileSize",
    ]
    private static let interestingWords = ["cloud", "local", "size", "placeholder", "available", "original", "resource", "deferred"]
    /// Never read: personal data, or getters that may load something heavy.
    private static let excludedWords = [
        "guid", "uuid", "location", "person", "face", "title", "caption", "keyword", "description",
        "name", "url", "path", "comment", "scene", "library", "thumbnail", "image", "data",
    ]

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

        step("Midiendo qué propiedades cuestan al recorrer…")
        Self.measurePropertyCosts(into: &report)

        // Fixed-seed shuffle: a representative, repeatable mix of photos, videos, local and iCloud items.
        var generator = SeededGenerator(seed: 0x5EED_F070)
        let shuffled = descriptors.shuffled(using: &generator)
        let detailSample = Array(shuffled.prefix(Self.detailSampleSize))
        var remaining = shuffled.dropFirst(detailSample.count)

        step("Cronometrando \(detailSample.count) elementos uno por uno…")
        let entries = await measureSteps(of: detailSample, into: &report)

        if !Task.isCancelled {
            step("Probando el orden de consulta…")
            var used = Set(detailSample.map(\.id))
            let sequential = Self.contiguousWindow(of: descriptors, excluding: used, count: Self.orderSampleSize)
            used.formUnion(sequential.map(\.id))
            let random = Array(remaining.filter { !used.contains($0.id) }.prefix(Self.orderSampleSize))
            used.formUnion(random.map(\.id))
            remaining = ArraySlice(remaining.filter { !used.contains($0.id) })
            report.sequentialResourceMs = averageResourceListCost(of: sequential)
            report.randomResourceMs = averageResourceListCost(of: random)
        }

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
            step("Buscando atajos en las API internas de Fotos…")
            report.keyProbes = Self.probeKeys(on: entries)
            report.runtimeNotes = Self.runtimeNotes()
        }

        if !Task.isCancelled {
            step("Probando la escritura de la caché…")
            report.cacheWriteMsPerRecord = await Self.cacheWriteCost()
        }

        report.totalSeconds = Self.seconds(overallStart.duration(to: clock.now))
        return report
    }

    // MARK: - Walking the library

    /// Times each property on its own slice of a fresh fetch, so every slice pays for creating its
    /// own assets and the difference with the base slice is the cost of that property alone.
    private static func measurePropertyCosts(into report: inout ScanDiagnosticsReport) {
        let clock = ContinuousClock()
        let options = PHFetchOptions()
        options.includeHiddenAssets = false
        options.includeAllBurstAssets = false

        var start = clock.now
        let result = PHAsset.fetchAssets(with: options)
        let total = result.count
        report.fetchQuerySeconds = seconds(start.duration(to: clock.now))

        let probes: [(name: String, read: (PHAsset) -> Void)] = [
            ("base", { _ in }),
            ("mediaSubtypes", { _ = $0.mediaSubtypes }),
            ("creationDate", { _ = $0.creationDate }),
            ("modificationDate", { _ = $0.modificationDate }),
            ("duration", { _ = $0.duration }),
            ("pixelWidth/Height", { _ = $0.pixelWidth; _ = $0.pixelHeight }),
            ("isFavorite", { _ = $0.isFavorite }),
            ("hasAdjustments", { _ = $0.hasAdjustments }),
            ("originalResourceChoice", { _ = $0.originalResourceChoice }),
            ("burstIdentifier", { _ = $0.burstIdentifier }),
            ("playbackStyle", { _ = $0.playbackStyle }),
        ]
        let sliceSize = min(1_000, total / probes.count)
        guard sliceSize >= 20 else { return }
        report.propertySliceSize = sliceSize

        for (index, probe) in probes.enumerated() {
            if Task.isCancelled { return }
            start = clock.now
            for position in (index * sliceSize)..<((index + 1) * sliceSize) {
                autoreleasepool {
                    let asset = result.object(at: position)
                    _ = asset.localIdentifier
                    _ = asset.mediaType
                    probe.read(asset)
                }
            }
            let perThousand = milliseconds(start.duration(to: clock.now)) * 1_000 / Double(sliceSize)
            if index == 0 {
                report.baseMsPerThousand = perThousand
            } else {
                report.propertyCosts.append(
                    DiagnosticPropertyCost(name: probe.name, msPerThousand: max(0, perThousand - report.baseMsPerThousand))
                )
            }
        }
    }

    private static func contiguousWindow(
        of descriptors: [RawAssetDescriptor],
        excluding used: Set<String>,
        count: Int
    ) -> [RawAssetDescriptor] {
        var window: [RawAssetDescriptor] = []
        for descriptor in descriptors[(descriptors.count / 3)...] where !used.contains(descriptor.id) {
            window.append(descriptor)
            if window.count == count { break }
        }
        return window
    }

    private func averageResourceListCost(of sample: [RawAssetDescriptor]) -> Double? {
        let clock = ContinuousClock()
        var totalMs = 0.0
        var measured = 0
        for descriptor in sample {
            if Task.isCancelled { break }
            guard let asset = adapter.asset(for: descriptor.id) else { continue }
            let start = clock.now
            _ = PhotoKitSizeMeasurer.fetchResources(for: asset)
            totalMs += Self.milliseconds(start.duration(to: clock.now))
            measured += 1
        }
        return measured > 0 ? totalMs / Double(measured) : nil
    }

    // MARK: - Measuring

    /// Times every step of a measurement, one element at a time, so the costs don't overlap.
    private func measureSteps(
        of sample: [RawAssetDescriptor],
        into report: inout ScanDiagnosticsReport
    ) async -> [DiagnosticSampleEntry] {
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
        var entries: [DiagnosticSampleEntry] = []
        var localListMs = 0.0
        var cloudListMs = 0.0

        for descriptor in sample {
            if Task.isCancelled { break }

            var start = clock.now
            guard let asset = adapter.asset(for: descriptor.id) else { continue }
            lookupMs += Self.milliseconds(start.duration(to: clock.now))

            start = clock.now
            let resources = PhotoKitSizeMeasurer.fetchResources(for: asset)
            let listElapsed = Self.milliseconds(start.duration(to: clock.now))
            listMs += listElapsed

            start = clock.now
            _ = PhotoKitSizeMeasurer.makeResourceDescriptors(from: resources)
            typesMs += Self.milliseconds(start.duration(to: clock.now))

            let primaryIndex = resources.firstIndex { $0.value.type == .photo || $0.value.type == .video }
                ?? (resources.isEmpty ? nil : 0)
            var primaryBreakdown: ResourceSizeBreakdown?
            var localVideoBytes: Int64?

            start = clock.now
            for (index, boxedResource) in resources.enumerated() {
                guard let breakdown = PhotoKitSizeMeasurer.metadataBreakdown(for: boxedResource.value) else {
                    slowCount += 1
                    if slowSamples.count < Self.slowPathSampleLimit {
                        slowSamples.append(boxedResource)
                    }
                    continue
                }
                if index == primaryIndex {
                    primaryBreakdown = breakdown
                }
                if boxedResource.value.type == .video, breakdown.availability == .local {
                    localVideoBytes = breakdown.localBytes
                }
            }
            metadataMs += Self.milliseconds(start.duration(to: clock.now))

            measured += 1
            resourceCount += resources.count

            if let primaryBreakdown {
                let isCloudOnly = primaryBreakdown.availability == .cloudOnly
                entries.append(
                    DiagnosticSampleEntry(
                        asset: asset,
                        isCloudOnly: isCloudOnly,
                        primaryBytes: isCloudOnly ? nil : primaryBreakdown.localBytes
                    )
                )
                if isCloudOnly {
                    cloudListMs += listElapsed
                } else {
                    localListMs += listElapsed
                }
            }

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

        let cloudCount = entries.reduce(0) { $0 + ($1.isCloudOnly ? 1 : 0) }
        let localCount = entries.count - cloudCount
        report.sampleEntries = entries.count
        report.sampleCloudOnly = cloudCount
        report.localResourceMs = localCount > 0 ? localListMs / Double(localCount) : nil
        report.cloudResourceMs = cloudCount > 0 ? cloudListMs / Double(cloudCount) : nil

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

        return entries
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

    // MARK: - Internal Photos API probes

    /// Reads candidate undocumented properties on the sample and checks whether any of them tells
    /// iCloud-only items apart, or gives the original size, without `assetResources(for:)`.
    private static func probeKeys(on entries: [DiagnosticSampleEntry]) -> [DiagnosticKeyProbe] {
        let sample = Array(entries.prefix(keyProbeSampleSize))
        guard !sample.isEmpty else { return [] }

        let clock = ContinuousClock()
        var probes: [DiagnosticKeyProbe] = []

        for key in candidateKeys() {
            if Task.isCancelled { break }
            var counts: [String: (count: Int, cloudOnly: Int)] = [:]
            var readCount = 0
            var sizeCompared = 0
            var sizeMatches = 0

            let start = clock.now
            for entry in sample {
                autoreleasepool {
                    let (readable, value) = safeValue(of: entry.asset, keyPath: key)
                    guard readable else { return }
                    readCount += 1
                    let (label, number) = describe(value, key: key)
                    var bucket = counts[label] ?? (count: 0, cloudOnly: 0)
                    bucket.count += 1
                    bucket.cloudOnly += entry.isCloudOnly ? 1 : 0
                    counts[label] = bucket
                    if let number, number > 0, let bytes = entry.primaryBytes, bytes > 0 {
                        sizeCompared += 1
                        if abs(number - bytes) <= max(1_024, bytes / 50) {
                            sizeMatches += 1
                        }
                    }
                }
            }
            guard readCount > 0 else { continue }
            let elapsed = milliseconds(start.duration(to: clock.now))

            var purity: Double?
            if counts.count >= 2, counts.count <= 10 {
                let correct = counts.values.reduce(0) { $0 + max($1.cloudOnly, $1.count - $1.cloudOnly) }
                purity = Double(correct) / Double(readCount)
            }
            let buckets = counts
                .map { DiagnosticValueBucket(value: $0.key, count: $0.value.count, cloudOnly: $0.value.cloudOnly) }
                .sorted { $0.count > $1.count }

            probes.append(
                DiagnosticKeyProbe(
                    key: key,
                    readCount: readCount,
                    msPerAsset: elapsed / Double(sample.count),
                    distinctValues: counts.count,
                    buckets: Array(buckets.prefix(6)),
                    cloudPurity: purity,
                    sizeCompared: sizeCompared,
                    sizeMatches: sizeMatches
                )
            )
        }
        return probes
    }

    private static func candidateKeys() -> [String] {
        var keys = curatedKeys
        let getters = propertyGetters(of: PHAsset.self)
        for name in getters.keys.sorted() where isInteresting(name) {
            let getter = getters[name] ?? name
            if !keys.contains(getter) {
                keys.append(getter)
            }
        }
        return Array(keys.prefix(maxKeyProbes))
    }

    private static func isInteresting(_ name: String) -> Bool {
        let lowered = name.lowercased()
        return interestingWords.contains { lowered.contains($0) } && !excludedWords.contains { lowered.contains($0) }
    }

    /// Calls a getter only when it exists, takes no arguments and returns an object or a scalar,
    /// so KVC can never raise for an unknown key or an unsupported return type.
    private static func safeValue(of root: NSObject, keyPath: String) -> (readable: Bool, value: Any?) {
        var current = root
        let parts = keyPath.split(separator: ".").map(String.init)
        for (index, part) in parts.enumerated() {
            guard isSafeGetter(part, on: current) else { return (false, nil) }
            let value = current.value(forKey: part)
            if index == parts.count - 1 {
                return (true, value)
            }
            guard let next = value as? NSObject else { return (true, nil) }
            current = next
        }
        return (false, nil)
    }

    private static func isSafeGetter(_ name: String, on object: NSObject) -> Bool {
        guard let cls = object_getClass(object),
              let method = class_getInstanceMethod(cls, NSSelectorFromString(name)),
              method_getNumberOfArguments(method) == 2 else {
            return false
        }
        return returnsObjectOrScalar(method)
    }

    private static func returnsObjectOrScalar(_ method: Method) -> Bool {
        let encoding = method_copyReturnType(method)
        defer { free(encoding) }
        guard let code = String(cString: encoding).drop(while: { "rnNoORV".contains($0) }).first else {
            return false
        }
        return "@cCsSiIlLqQfdB".contains(code)
    }

    private static func describe(_ value: Any?, key: String) -> (label: String, number: Int64?) {
        guard let value else { return ("nil", nil) }
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return (number.boolValue ? "true" : "false", nil)
            }
            return (number.stringValue, number.int64Value)
        }
        if let string = value as? String {
            return (key.lowercased().contains("typeidentifier") ? String(string.prefix(48)) : "(texto)", nil)
        }
        return ("(\(String(describing: type(of: value))))", nil)
    }

    /// Names of the relevant Photos internals, so the next version can target what this iOS has.
    private static func runtimeNotes() -> [String] {
        var lines: [String] = []
        let assetProperties = propertyGetters(of: PHAsset.self).keys.filter { isInteresting($0) }.sorted()
        lines.append("PHAsset (filtradas): " + assetProperties.prefix(60).joined(separator: ", "))
        lines.append("PHFetchOptions: " + propertyGetters(of: PHFetchOptions.self).keys.sorted().prefix(40).joined(separator: ", "))
        lines.append("PHAssetResource: " + propertyGetters(of: PHAssetResource.self).keys.sorted().prefix(40).joined(separator: ", "))
        lines.append("PHAssetResource (métodos de clase): " + classMethodNames(of: PHAssetResource.self).sorted().prefix(30).joined(separator: ", "))

        let propertySetClasses = photosClassNames().filter { $0.hasPrefix("PH") && $0.hasSuffix("Properties") }.sorted()
        for name in propertySetClasses.prefix(30) {
            guard let cls = NSClassFromString(name) else { continue }
            var parts: [String] = []
            if let setName = classObjectValue(cls, "propertySetName") as? String {
                parts.append("set=\(setName)")
            }
            if let keys = classObjectValue(cls, "propertiesToFetch") as? [Any] {
                parts.append("fetch=" + keys.prefix(12).map { "\($0)" }.joined(separator: "/"))
            }
            let properties = propertyGetters(of: cls).keys.sorted().prefix(12)
            if !properties.isEmpty {
                parts.append("props=" + properties.joined(separator: "/"))
            }
            lines.append("\(name): " + parts.joined(separator: " "))
        }
        return lines
    }

    /// Declared properties of exactly this class, mapped to their getter (custom `G` attribute or the name).
    private static func propertyGetters(of cls: AnyClass) -> [String: String] {
        var count: UInt32 = 0
        guard let list = class_copyPropertyList(cls, &count) else { return [:] }
        defer { free(list) }
        var getters: [String: String] = [:]
        for index in 0..<Int(count) {
            let property = list[index]
            let name = String(cString: property_getName(property))
            var getter = name
            if let attributes = property_getAttributes(property) {
                for attribute in String(cString: attributes).split(separator: ",") where attribute.hasPrefix("G") {
                    getter = String(attribute.dropFirst())
                }
            }
            getters[name] = getter
        }
        return getters
    }

    private static func classMethodNames(of cls: AnyClass) -> [String] {
        guard let metaclass = object_getClass(cls) else { return [] }
        var count: UInt32 = 0
        guard let list = class_copyMethodList(metaclass, &count) else { return [] }
        defer { free(list) }
        return (0..<Int(count)).map { NSStringFromSelector(method_getName(list[$0])) }
    }

    private static func photosClassNames() -> [String] {
        guard let image = class_getImageName(PHAsset.self) else { return [] }
        var count: UInt32 = 0
        guard let names = objc_copyClassNamesForImage(image, &count) else { return [] }
        defer { free(names) }
        return (0..<Int(count)).map { String(cString: names[$0]) }
    }

    /// Calls a no-argument class method that returns an object, if the class has one.
    private static func classObjectValue(_ cls: AnyClass, _ selectorName: String) -> Any? {
        let selector = NSSelectorFromString(selectorName)
        guard let method = class_getClassMethod(cls, selector),
              method_getNumberOfArguments(method) == 2 else {
            return nil
        }
        let encoding = method_copyReturnType(method)
        defer { free(encoding) }
        guard String(cString: encoding).hasPrefix("@") else { return nil }
        typealias ObjectGetter = @convention(c) (AnyObject, Selector) -> Unmanaged<AnyObject>?
        let getter = unsafeBitCast(method_getImplementation(method), to: ObjectGetter.self)
        return getter(cls as AnyObject, selector)?.takeUnretainedValue()
    }

    // MARK: - Cache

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
