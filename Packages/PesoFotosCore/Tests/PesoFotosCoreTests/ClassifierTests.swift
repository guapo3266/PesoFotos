import Foundation
import PesoFotosCore
import Testing

@Suite("DefaultAssetClassifier")
struct ClassifierTests {
    private let classifier = DefaultAssetClassifier()

    private func measurement(
        availability: LocalAvailability = .local,
        bytes: Int64 = 1_000,
        method: LocalSizeMethod = .resourceStreamByteCount,
        codec: String? = nil,
        isProRes: Bool = false
    ) -> AssetMeasurementResult {
        AssetMeasurementResult(
            availability: availability,
            totalLocalBytes: bytes,
            primaryMethod: method,
            videoCodecFourCC: codec,
            isProRes: isProRes
        )
    }

    @Test func classifiesPlainPhoto() {
        let descriptor = RawAssetDescriptor(id: "p1", mediaKind: .photo)
        let categories = classifier.classify(descriptor: descriptor, measurement: measurement())
        #expect(categories == [.all, .photos])
        #expect(!DefaultAssetClassifier.isRAW(descriptor: descriptor))
    }

    @Test func classifiesPlainVideo() {
        let descriptor = RawAssetDescriptor(id: "v1", mediaKind: .video)
        let categories = classifier.classify(
            descriptor: descriptor,
            measurement: measurement(method: .avURLAssetTotalAllocated, codec: "hvc1", isProRes: false)
        )
        #expect(categories == [.all, .videos])
    }

    @Test func classifiesLivePhotoNonExclusively() {
        let descriptor = RawAssetDescriptor(id: "l1", mediaKind: .photo, isLivePhoto: true)
        let categories = classifier.classify(descriptor: descriptor, measurement: measurement())
        #expect(categories == [.all, .photos, .livePhotos])
    }

    @Test func classifiesScreenshotNonExclusively() {
        let descriptor = RawAssetDescriptor(id: "s1", mediaKind: .photo, isScreenshot: true)
        let categories = classifier.classify(descriptor: descriptor, measurement: measurement())
        #expect(categories == [.all, .photos, .screenshots])
    }

    @Test func classifiesRawPlusHeicViaAlternatePhotoResource() {
        let descriptor = RawAssetDescriptor(
            id: "raw-heic",
            mediaKind: .photo,
            originalChoiceIsRAW: false,
            resources: [
                ResourceDescriptor(
                    typeRawValue: 1,
                    typeLabel: "photo",
                    filename: "IMG_0001.HEIC",
                    utIdentifier: "public.heic",
                    conformsToRAW: false,
                    pixelWidth: 4032,
                    pixelHeight: 3024
                ),
                ResourceDescriptor(
                    typeRawValue: 4,
                    typeLabel: "alternatePhoto",
                    filename: "IMG_0001.DNG",
                    utIdentifier: "com.adobe.raw-image",
                    conformsToRAW: true,
                    pixelWidth: 4032,
                    pixelHeight: 3024
                ),
            ]
        )
        let categories = classifier.classify(descriptor: descriptor, measurement: measurement())
        #expect(categories == [.all, .photos, .rawOrProRes])
        #expect(DefaultAssetClassifier.isRAW(descriptor: descriptor))
    }

    @Test func classifiesRawViaOriginalChoiceFlag() {
        let descriptor = RawAssetDescriptor(
            id: "raw-flag",
            mediaKind: .photo,
            originalChoiceIsRAW: true,
            resources: [
                ResourceDescriptor(
                    typeRawValue: 1,
                    typeLabel: "photo",
                    filename: "IMG_0002.HEIC",
                    utIdentifier: "public.heic",
                    conformsToRAW: false
                ),
            ]
        )
        let categories = classifier.classify(descriptor: descriptor, measurement: measurement())
        #expect(categories == [.all, .photos, .rawOrProRes])
        #expect(DefaultAssetClassifier.isRAW(descriptor: descriptor))
    }

    @Test func classifiesProResVideoWithoutMarkingIsRAW() {
        let descriptor = RawAssetDescriptor(id: "prores", mediaKind: .video)
        let result = measurement(method: .avURLAssetTotalAllocated, codec: "apch", isProRes: true)
        let categories = classifier.classify(descriptor: descriptor, measurement: result)
        #expect(categories == [.all, .videos, .rawOrProRes])
        #expect(DefaultAssetClassifier.isRawOrProRes(descriptor: descriptor, measurement: result))
        #expect(!DefaultAssetClassifier.isRAW(descriptor: descriptor))
    }

    @Test func classifiesOverlappingRawScreenshotAndLivePhoto() {
        let descriptor = RawAssetDescriptor(
            id: "combo",
            mediaKind: .photo,
            isLivePhoto: true,
            isScreenshot: true,
            originalChoiceIsRAW: true
        )
        let categories = classifier.classify(descriptor: descriptor, measurement: measurement())
        #expect(categories == [.all, .photos, .livePhotos, .screenshots, .rawOrProRes])
    }

    @Test func mapsCodecDisplayNames() {
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "ap4x") == "ProRes 4444 XQ")
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "ap4h") == "ProRes 4444")
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "apch") == "ProRes 422 HQ")
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "apcn") == "ProRes 422")
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "apcs") == "ProRes 422 LT")
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "apco") == "ProRes 422 Proxy")
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "aprh") == "ProRes RAW HQ")
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "aprn") == "ProRes RAW")
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "hvc1") == "HEVC")
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "hev1") == "HEVC")
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "avc1") == "H.264")
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "mp4v") == "mp4v")
        #expect(MediaAssetItem.codecDisplayName(forFourCC: "   ") == nil)
        #expect(MediaAssetItem.codecDisplayName(forFourCC: nil) == nil)
    }

    @Test func resourceSignatureIsOrderIndependentAndCollisionSafe() {
        let r1 = ResourceDescriptor(
            typeRawValue: 1,
            typeLabel: "photo",
            filename: "IMG_1|a.HEIC",
            utIdentifier: "public.heic",
            conformsToRAW: false,
            pixelWidth: 4032,
            pixelHeight: 3024
        )
        let r2 = ResourceDescriptor(
            typeRawValue: 9,
            typeLabel: "pairedVideo",
            filename: "IMG_1.MOV",
            utIdentifier: "com.apple.quicktime-movie",
            conformsToRAW: false,
            pixelWidth: 1920,
            pixelHeight: 1080
        )

        let sigA = RawAssetDescriptor.computeResourceSignature(for: [r1, r2])
        let sigB = RawAssetDescriptor.computeResourceSignature(for: [r2, r1])
        #expect(sigA == sigB)

        let nilName = ResourceDescriptor(
            typeRawValue: 1,
            typeLabel: "photo",
            filename: nil,
            utIdentifier: "public.heic",
            conformsToRAW: false
        )
        let emptyName = ResourceDescriptor(
            typeRawValue: 1,
            typeLabel: "photo",
            filename: "",
            utIdentifier: "public.heic",
            conformsToRAW: false
        )
        #expect(
            RawAssetDescriptor.computeResourceSignature(for: [nilName])
                != RawAssetDescriptor.computeResourceSignature(for: [emptyName])
        )
    }

    @Test func emptyDescriptorResourcesUsesLightweightV2Signature() {
        let base = RawAssetDescriptor(
            id: "fast-1",
            mediaKind: .video,
            isLivePhoto: false,
            hasAdjustments: true,
            originalChoiceIsRAW: false,
            duration: 12.3456,
            pixelWidth: 3840,
            pixelHeight: 2160,
            resources: []
        )
        #expect(base.resourceSignature == "v2|video|3840x2160|12346|1|0|0")

        let resized = RawAssetDescriptor(
            id: "fast-1",
            mediaKind: .video,
            isLivePhoto: false,
            hasAdjustments: true,
            originalChoiceIsRAW: false,
            duration: 12.3456,
            pixelWidth: 1920,
            pixelHeight: 1080,
            resources: []
        )
        #expect(resized.resourceSignature != base.resourceSignature)

        let nanDuration = RawAssetDescriptor(
            id: "fast-nan",
            mediaKind: .photo,
            duration: .nan,
            pixelWidth: 4032,
            pixelHeight: 3024,
            resources: []
        )
        #expect(nanDuration.resourceSignature == "v2|photo|4032x3024|0|0|0|0")
    }

    @Test func classifiesRawFromMeasurementResourcesAndFlagWhenDescriptorResourcesEmpty() {
        let descriptor = RawAssetDescriptor(
            id: "lazy-raw",
            mediaKind: .photo,
            originalChoiceIsRAW: false,
            resources: []
        )
        let withRawResource = AssetMeasurementResult(
            availability: .local,
            totalLocalBytes: 40_000,
            primaryMethod: .resourceStreamByteCount,
            resources: [
                ResourceDescriptor(
                    typeRawValue: 4,
                    typeLabel: "alternatePhoto",
                    filename: "IMG_42.DNG",
                    utIdentifier: "com.adobe.raw-image",
                    conformsToRAW: true,
                    pixelWidth: 4032,
                    pixelHeight: 3024
                ),
            ],
            isRAW: false
        )
        #expect(classifier.classify(descriptor: descriptor, measurement: withRawResource) == [.all, .photos, .rawOrProRes])
        #expect(DefaultAssetClassifier.isRAW(descriptor: descriptor, measurement: withRawResource))
        #expect(!DefaultAssetClassifier.isRAW(descriptor: descriptor))

        let withRawFlagOnly = AssetMeasurementResult(
            availability: .local,
            totalLocalBytes: 40_000,
            primaryMethod: .resourceStreamByteCount,
            resources: [],
            isRAW: true
        )
        #expect(classifier.classify(descriptor: descriptor, measurement: withRawFlagOnly) == [.all, .photos, .rawOrProRes])
        #expect(DefaultAssetClassifier.isRAW(descriptor: descriptor, measurement: withRawFlagOnly))
    }
}
