import Foundation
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
