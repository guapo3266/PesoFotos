import SwiftUI
import UIKit

struct ZoomableImageView: View {
    let image: UIImage

    @State private var scale: CGFloat = 1.0
    @State private var lastScale: CGFloat = 1.0
    @State private var offset: CGSize = .zero
    @State private var lastOffset: CGSize = .zero

    private let minScale: CGFloat = 1.0
    private let maxScale: CGFloat = 5.0

    var body: some View {
        GeometryReader { proxy in
            let containerSize = proxy.size

            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(width: containerSize.width, height: containerSize.height)
                .scaleEffect(scale)
                .offset(offset)
                .contentShape(.rect)
                .gesture(
                    SimultaneousGesture(
                        magnifyGesture(containerSize: containerSize),
                        panGesture(containerSize: containerSize)
                    )
                )
                .onTapGesture(count: 2) {
                    withAnimation(.spring(duration: 0.28)) {
                        if scale > 1.05 {
                            scale = 1.0
                            lastScale = 1.0
                            offset = .zero
                            lastOffset = .zero
                        } else {
                            scale = 2.5
                            lastScale = 2.5
                        }
                    }
                }
        }
        .clipped()
    }

    private func magnifyGesture(containerSize: CGSize) -> some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let proposed = lastScale * value.magnification
                scale = min(maxScale, max(minScale, proposed))
                offset = clampedOffset(offset, for: scale, containerSize: containerSize)
            }
            .onEnded { _ in
                lastScale = scale
                if scale <= 1.02 {
                    withAnimation(.spring(duration: 0.24)) {
                        scale = 1.0
                        lastScale = 1.0
                        offset = .zero
                        lastOffset = .zero
                    }
                } else {
                    lastOffset = clampedOffset(offset, for: scale, containerSize: containerSize)
                    offset = lastOffset
                }
            }
    }

    private func panGesture(containerSize: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { value in
                guard scale > 1.02 else { return }
                let proposed = CGSize(
                    width: lastOffset.width + value.translation.width,
                    height: lastOffset.height + value.translation.height
                )
                offset = clampedOffset(proposed, for: scale, containerSize: containerSize)
            }
            .onEnded { _ in
                guard scale > 1.02 else { return }
                lastOffset = offset
            }
    }

    private func clampedOffset(
        _ proposed: CGSize,
        for currentScale: CGFloat,
        containerSize: CGSize
    ) -> CGSize {
        let maxX = max(0, (containerSize.width * (currentScale - 1)) / 2)
        let maxY = max(0, (containerSize.height * (currentScale - 1)) / 2)
        return CGSize(
            width: min(maxX, max(-maxX, proposed.width)),
            height: min(maxY, max(-maxY, proposed.height))
        )
    }
}
