import Foundation
import PesoFotosCore
@testable import PesoFotos
import Testing

@Suite("ScanDiagnosticsReport")
struct ScanDiagnosticsReportTests {
    private func makeReport(concurrency: [ConcurrencySample]) -> ScanDiagnosticsReport {
        var report = ScanDiagnosticsReport()
        report.metadataFastPath = true
        report.libraryCount = 33_120
        report.videoCount = 1_200
        report.photoCount = 31_920
        report.enumerationSeconds = 1.5
        report.sampleCount = 600
        report.resourceCount = 1_400
        report.assetLookupMs = 0.01
        report.resourceListMs = 2.9
        report.typeInfoMs = 0.1
        report.metadataMs = 0.3
        report.concurrency = concurrency
        return report
    }

    @Test("Names the slowest step and reports that iOS does not scale")
    func flagsSerialBottleneck() {
        let report = makeReport(concurrency: [
            ConcurrencySample(level: 1, itemCount: 250, seconds: 0.83),
            ConcurrencySample(level: 4, itemCount: 250, seconds: 0.80),
            ConcurrencySample(level: 8, itemCount: 250, seconds: 0.78),
            ConcurrencySample(level: 16, itemCount: 250, seconds: 0.79),
        ])

        let conclusions = report.conclusions
        #expect(conclusions.contains { $0.contains("lista de archivos") })
        #expect(conclusions.contains { $0.contains("casi no escala") })
        #expect(!conclusions.contains { $0.contains("sí escala") })
        #expect(report.bestConcurrency?.level == 8)
        #expect(conclusions.contains { $0.hasPrefix("Estimación desde cero con 8 a la vez") })
    }

    @Test("Recommends more concurrency when throughput grows with it")
    func recommendsConcurrencyWhenItScales() {
        let report = makeReport(concurrency: [
            ConcurrencySample(level: 1, itemCount: 250, seconds: 1.0),
            ConcurrencySample(level: 16, itemCount: 250, seconds: 0.2),
        ])

        #expect(report.conclusions.contains { $0.contains("sí escala") && $0.contains("16 a la vez") })
    }

    @Test("Mentions the byte-streaming fallback and is fully included in the copyable text")
    func reportsSlowPathAndText() {
        var report = makeReport(concurrency: [ConcurrencySample(level: 1, itemCount: 100, seconds: 0.5)])
        report.slowResourceCount = 14
        report.slowAverageMs = 42
        report.device = "iPhone17,1"

        #expect(report.conclusions.contains { $0.contains("byte a byte") && $0.contains("42 ms") })
        let text = report.text
        #expect(text.contains("iPhone17,1"))
        #expect(text.contains("- 1: 200 por segundo"))
        for line in report.conclusions {
            #expect(text.contains(line))
        }
    }

    @Test("Flags an expensive property while walking the library")
    func flagsExpensiveProperty() {
        var report = makeReport(concurrency: [])
        report.propertySliceSize = 1_000
        report.baseMsPerThousand = 40
        report.propertyCosts = [
            DiagnosticPropertyCost(name: "hasAdjustments", msPerThousand: 3),
            DiagnosticPropertyCost(name: "originalResourceChoice", msPerThousand: 610),
        ]

        #expect(report.conclusions.contains { $0.contains("«originalResourceChoice»") && $0.contains("0.61 ms") && $0.contains("~20 s") })
        #expect(report.text.contains("- originalResourceChoice: +610 ms"))
    }

    @Test("Recommends walking in library order only when it is clearly cheaper")
    func comparesResourceOrder() {
        var report = makeReport(concurrency: [])
        report.sequentialResourceMs = 0.9
        report.randomResourceMs = 2.7
        #expect(report.conclusions.contains { $0.contains("3.0x") && $0.contains("en ese orden") })

        report.randomResourceMs = 1.0
        #expect(report.conclusions.contains { $0.hasPrefix("El orden no cambia") })
    }

    @Test("Spots internal properties that tell iCloud-only items apart or give the original size")
    func spotsInternalShortcuts() {
        var report = makeReport(concurrency: [])
        report.sampleEntries = 600
        report.sampleCloudOnly = 342
        report.keyProbes = [
            DiagnosticKeyProbe(
                key: "kind",
                readCount: 300,
                msPerAsset: 0.001,
                distinctValues: 2,
                buckets: [
                    DiagnosticValueBucket(value: "0", count: 280, cloudOnly: 160),
                    DiagnosticValueBucket(value: "1", count: 20, cloudOnly: 11),
                ],
                cloudPurity: 0.58,
                sizeCompared: 0,
                sizeMatches: 0
            ),
            DiagnosticKeyProbe(
                key: "cloudPlaceholderKind",
                readCount: 300,
                msPerAsset: 0.002,
                distinctValues: 2,
                buckets: [
                    DiagnosticValueBucket(value: "3", count: 171, cloudOnly: 171),
                    DiagnosticValueBucket(value: "0", count: 129, cloudOnly: 1),
                ],
                cloudPurity: 0.997,
                sizeCompared: 0,
                sizeMatches: 0
            ),
            DiagnosticKeyProbe(
                key: "originalFilesize",
                readCount: 300,
                msPerAsset: 0.4,
                distinctValues: 300,
                buckets: [],
                cloudPurity: nil,
                sizeCompared: 129,
                sizeMatches: 127
            ),
        ]

        let conclusions = report.conclusions
        #expect(conclusions.contains { $0.hasPrefix("«cloudPlaceholderKind» distingue") && $0.contains("~57%") })
        #expect(!conclusions.contains { $0.hasPrefix("«kind»") })
        #expect(conclusions.contains { $0.hasPrefix("«originalFilesize» da el tamaño") && $0.contains("127 de 129") })
        #expect(report.text.contains("- cloudPlaceholderKind: 0.002 ms · 2 valores: 3×171 (iCloud 171), 0×129 (iCloud 1) · acierta iCloud 100%"))
        #expect(report.text.contains("- originalFilesize: 0.400 ms · 300 valores · tamaño coincide 127 de 129"))

        report.keyProbes = [report.keyProbes[0]]
        #expect(report.conclusions.contains { $0.hasPrefix("Ninguna de las 1 propiedades internas") })
    }

    @Test("Summarizes the shortcut and every disagreement with the exact measurement")
    func summarizesShortcut() {
        var report = makeReport(concurrency: [])
        report.hintsAvailable = true
        report.hintValidated = 1_500
        report.hintCloudSkips = 880
        report.hintLocalShortcuts = 560
        report.hintNeedsResources = 60
        report.hintMsPerAsset = 0.012

        let clean = report.conclusions
        #expect(clean.contains {
            $0 == "Ruta rápida: evita la consulta lenta en el 96% (880 solo iCloud y 560 con el tamaño del original) y coincide con la medición exacta en 1500 de 1500, a 0.012 ms por elemento."
        })
        #expect(!clean.contains { $0.hasPrefix("La ruta rápida falló") })

        report.hintCloudWrong = 2
        report.hintMissedBytes = 3_400_000
        report.hintLocalWrong = 1
        report.hintOvercountBytes = 1_200_000
        #expect(report.conclusions.contains {
            $0 == "La ruta rápida falló en 3: 2 locales tomados por iCloud (3.4 MB sin contar) y 1 con otro tamaño (1.2 MB de más)."
        })
        #expect(report.text.contains("- Solo iCloud sin consulta: 880 (fallos: 2, 3.4 MB sin contar)"))
    }

    @Test("Does not blame properties the scan no longer reads")
    func ignoresUnreadProperties() {
        var report = makeReport(concurrency: [])
        report.propertySliceSize = 1_000
        report.propertyCosts = [
            DiagnosticPropertyCost(name: "originalResourceChoice", msPerThousand: 520, usedByScan: false),
        ]

        #expect(!report.conclusions.contains { $0.contains("originalResourceChoice") })
        #expect(report.text.contains("- originalResourceChoice: +520 ms (no se lee al escanear)"))
    }

    @Test("Reports the scan rate once it is no longer bound by the resource query")
    func reportsFastScanRate() {
        var report = makeReport(concurrency: [
            ConcurrencySample(level: 1, itemCount: 250, seconds: 0.05),
            ConcurrencySample(level: 16, itemCount: 250, seconds: 0.04),
        ])
        report.batchMsPerAsset = 0.08
        report.batchCompared = 100
        report.batchMatches = 100

        let conclusions = report.conclusions
        #expect(conclusions.contains { $0.hasPrefix("El escaneo ya mide ~6250 elementos por segundo (con 16 a la vez)") })
        #expect(!conclusions.contains { $0.contains("escala") })
        #expect(conclusions.contains {
            $0 == "Consulta en lote (privada): 0.080 ms por elemento frente a 2.90 ms una por una; coincide en 100 de 100."
        })
    }

    @Test("Original-size shortcut never takes RAW files and builds a one-resource result")
    func originalShortcutResult() {
        #expect(PhotoKitAssetHints.conformsToRAW("com.adobe.raw-image"))
        #expect(PhotoKitAssetHints.conformsToRAW("public.camera-raw-image"))
        #expect(!PhotoKitAssetHints.conformsToRAW("public.heic"))
        #expect(!PhotoKitAssetHints.conformsToRAW("public.jpeg"))

        let descriptor = RawAssetDescriptor(id: "a", mediaKind: .photo, pixelWidth: 4032, pixelHeight: 3024)
        let result = PhotoKitSizeMeasurer.originalOnlyResult(
            bytes: 2_400_000,
            filename: "IMG_0001.HEIC",
            uti: "public.heic",
            descriptor: descriptor
        )
        #expect(result.availability == .local)
        #expect(result.totalLocalBytes == 2_400_000)
        #expect(result.primaryMethod == .assetOriginalMetadata)
        #expect(result.breakdown.count == 1)
        #expect(result.resources.first?.filename == "IMG_0001.HEIC")
        #expect(result.resources.first?.typeRawValue == 1)
        #expect(!result.isRAW)
    }

    @Test("Seeded shuffles are repeatable")
    func seededGeneratorIsDeterministic() {
        var first = SeededGenerator(seed: 7)
        var second = SeededGenerator(seed: 7)
        let a = Array(0..<50).shuffled(using: &first)
        let b = Array(0..<50).shuffled(using: &second)
        #expect(a == b)
        #expect(a != Array(0..<50))
    }
}
