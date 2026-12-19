import PesoFotosCore
import SwiftUI
import UIKit

/// Photos-style "slide your finger to select": a mostly horizontal drag that starts on an item
/// selects (or deselects, if that item was already selected) every item between the first and the
/// current one. Vertical drags keep scrolling. Holding the finger near the top or bottom edge
/// auto-scrolls so the range can grow past the screen.
///
/// Usage: give every item `.dragSelectionFrame(id:in:)`, then put `.dragToSelect(...)` on their
/// container (the lazy stack or grid, not the header above it). Both share the coordinate space
/// named "pesofotos.dragSelect" (written as a literal: it is read from nonisolated geometry closures).

/// Item frames in the container's coordinate space. They don't change while scrolling, so they are
/// stored outside SwiftUI state and never trigger a re-render.
final class DragSelectionFrames {
    private var framesByID: [String: (frame: CGRect, stamp: UInt64)] = [:]
    private var nextStamp: UInt64 = 0

    func set(_ frame: CGRect, for id: String) {
        nextStamp &+= 1
        framesByID[id] = (frame, nextStamp)
    }

    /// Off-screen cells keep their last frame. After a re-sort or filter change, those stale frames
    /// may overlap visible cells, so the most recently reported frame wins.
    func id(at point: CGPoint, isCandidate: (String) -> Bool) -> String? {
        var best: (id: String, stamp: UInt64)?
        for (id, entry) in framesByID where entry.frame.contains(point) && isCandidate(id) {
            if let current = best, current.stamp >= entry.stamp {
                continue
            }
            best = (id, entry.stamp)
        }
        return best?.id
    }
}

/// Selection state of a single drag.
final class DragSelectionSession {
    let frames = DragSelectionFrames()

    private var orderedIDs: [String] = []
    private var indexByID: [String: Int] = [:]
    private var baseSelection: Set<String> = []
    private var anchorIndex: Int?
    private var lastIndex: Int?
    private var addsToSelection = true

    func begin(at point: CGPoint, items: [MediaAssetItem], currentSelection: Set<String>) -> Set<String>? {
        orderedIDs = items.map(\.id)
        indexByID = Dictionary(uniqueKeysWithValues: orderedIDs.enumerated().map { ($0.element, $0.offset) })
        baseSelection = currentSelection
        anchorIndex = nil
        lastIndex = nil
        return move(to: point)
    }

    func move(to point: CGPoint) -> Set<String>? {
        guard !orderedIDs.isEmpty,
              let id = frames.id(at: point, isCandidate: { indexByID[$0] != nil }),
              let index = indexByID[id] else {
            return nil
        }

        guard let anchor = anchorIndex else {
            // The drag may start in a gap between cells: anchor on the first item it touches.
            anchorIndex = index
            lastIndex = index
            addsToSelection = !baseSelection.contains(id)
            return selection(from: index, to: index)
        }

        guard index != lastIndex else { return nil }
        lastIndex = index
        return selection(from: anchor, to: index)
    }

    func end() {
        anchorIndex = nil
        lastIndex = nil
        orderedIDs = []
        indexByID = [:]
        baseSelection = []
    }

    private func selection(from anchor: Int, to index: Int) -> Set<String> {
        let range = Set(orderedIDs[min(anchor, index)...max(anchor, index)])
        return addsToSelection ? baseSelection.union(range) : baseSelection.subtracting(range)
    }
}

extension View {
    /// Reports this item's frame to the drag-to-select container.
    func dragSelectionFrame(id: String, in session: DragSelectionSession) -> some View {
        onGeometryChange(for: CGRect.self) { proxy in
            proxy.frame(in: .named("pesofotos.dragSelect"))
        } action: { frame in
            session.frames.set(frame, for: id)
        }
    }

    /// Enables drag-to-select over the items of this container while `isActive`.
    func dragToSelect(
        isActive: Bool,
        session: DragSelectionSession,
        items: [MediaAssetItem],
        selectedIDs: Set<String>,
        onSelectionChange: @escaping (Set<String>) -> Void
    ) -> some View {
        gesture(
            DragSelectionGesture(
                isActive: isActive,
                onBegan: { point in
                    if let selection = session.begin(at: point, items: items, currentSelection: selectedIDs) {
                        onSelectionChange(selection)
                    }
                },
                onChanged: { point in
                    if let selection = session.move(to: point) {
                        onSelectionChange(selection)
                    }
                },
                onEnded: {
                    session.end()
                }
            )
        )
        .coordinateSpace(.named("pesofotos.dragSelect"))
        .sensoryFeedback(.selection, trigger: selectedIDs.count) { _, _ in isActive }
    }
}

/// UIKit pan so it can coexist with the enclosing `ScrollView`: it only begins on a mostly horizontal
/// movement (vertical ones fail it immediately and scroll as usual) and makes the scroll view's pan
/// wait for it, exactly like the Photos app.
struct DragSelectionGesture: UIGestureRecognizerRepresentable {
    var isActive: Bool
    var onBegan: (CGPoint) -> Void
    var onChanged: (CGPoint) -> Void
    var onEnded: () -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> UIPanGestureRecognizer {
        let recognizer = UIPanGestureRecognizer()
        recognizer.maximumNumberOfTouches = 1
        recognizer.delegate = context.coordinator
        context.coordinator.isActive = isActive
        return recognizer
    }

    func updateUIGestureRecognizer(_ recognizer: UIPanGestureRecognizer, context: Context) {
        context.coordinator.isActive = isActive
        context.coordinator.onChanged = onChanged
        if !isActive, recognizer.state == .began || recognizer.state == .changed {
            // Selection mode ended mid-drag: cancel the gesture.
            recognizer.isEnabled = false
            recognizer.isEnabled = true
        }
    }

    func handleUIGestureRecognizerAction(_ recognizer: UIPanGestureRecognizer, context: Context) {
        let coordinator = context.coordinator
        coordinator.onChanged = onChanged

        switch recognizer.state {
        case .began:
            coordinator.attachScrollView(for: recognizer)
            let point = context.converter.location(in: .named("pesofotos.dragSelect"))
            coordinator.recordEvent(at: point)
            onBegan(point)
            coordinator.updateAutoscroll(for: recognizer)
        case .changed:
            let point = context.converter.location(in: .named("pesofotos.dragSelect"))
            coordinator.recordEvent(at: point)
            onChanged(point)
            coordinator.updateAutoscroll(for: recognizer)
        case .ended, .cancelled, .failed:
            coordinator.stopAutoscroll()
            onEnded()
        default:
            break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var isActive = false
        var onChanged: ((CGPoint) -> Void)?

        private weak var scrollView: UIScrollView?
        private var displayLink: CADisplayLink?
        private var autoscrollSpeed: CGFloat = 0
        private var lastEventLocation: CGPoint = .zero
        private var contentOffsetAtLastEvent: CGFloat = 0

        private let edgeZone: CGFloat = 80
        private let maxSpeed: CGFloat = 1_400 // points per second

        // MARK: UIGestureRecognizerDelegate

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            isActive
        }

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            guard isActive, let pan = gestureRecognizer as? UIPanGestureRecognizer else { return false }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldBeRequiredToFailBy otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // The scroll view waits for us; we fail at once on vertical drags, so scrolling is unaffected.
            isActive && otherGestureRecognizer.view is UIScrollView && otherGestureRecognizer is UIPanGestureRecognizer
        }

        // MARK: Autoscroll

        func attachScrollView(for recognizer: UIGestureRecognizer) {
            scrollView = Self.enclosingScrollView(for: recognizer)
        }

        func recordEvent(at location: CGPoint) {
            lastEventLocation = location
            contentOffsetAtLastEvent = scrollView?.contentOffset.y ?? 0
        }

        func updateAutoscroll(for recognizer: UIGestureRecognizer) {
            guard let scrollView else { return }
            let location = recognizer.location(in: scrollView)
            let visibleTop = scrollView.contentOffset.y + scrollView.adjustedContentInset.top
            let visibleBottom = scrollView.contentOffset.y + scrollView.bounds.height - scrollView.adjustedContentInset.bottom

            if location.y < visibleTop + edgeZone {
                autoscrollSpeed = -maxSpeed * min(1, (visibleTop + edgeZone - location.y) / edgeZone)
            } else if location.y > visibleBottom - edgeZone {
                autoscrollSpeed = maxSpeed * min(1, (location.y - (visibleBottom - edgeZone)) / edgeZone)
            } else {
                autoscrollSpeed = 0
            }

            if autoscrollSpeed == 0 {
                stopDisplayLink()
            } else if displayLink == nil {
                let link = CADisplayLink(target: self, selector: #selector(autoscrollTick(_:)))
                link.add(to: .main, forMode: .common)
                displayLink = link
            }
        }

        func stopAutoscroll() {
            autoscrollSpeed = 0
            stopDisplayLink()
            scrollView = nil
        }

        @objc private func autoscrollTick(_ link: CADisplayLink) {
            guard let scrollView, autoscrollSpeed != 0 else {
                stopDisplayLink()
                return
            }
            let minOffset = -scrollView.adjustedContentInset.top
            let maxOffset = max(
                minOffset,
                scrollView.contentSize.height - scrollView.bounds.height + scrollView.adjustedContentInset.bottom
            )
            let elapsed = max(1.0 / 120.0, min(1.0 / 30.0, link.targetTimestamp - link.timestamp))
            let current = scrollView.contentOffset.y
            let target = min(maxOffset, max(minOffset, current + autoscrollSpeed * CGFloat(elapsed)))
            guard target != current else { return }

            scrollView.contentOffset.y = target
            // The finger stays still while the content moves under it.
            let delta = target - contentOffsetAtLastEvent
            onChanged?(CGPoint(x: lastEventLocation.x, y: lastEventLocation.y + delta))
        }

        private func stopDisplayLink() {
            displayLink?.invalidate()
            displayLink = nil
        }

        private static func enclosingScrollView(for recognizer: UIGestureRecognizer) -> UIScrollView? {
            guard let view = recognizer.view else { return nil }
            var candidate: UIView? = view
            while let current = candidate {
                if let scrollView = current as? UIScrollView { return scrollView }
                candidate = current.superview
            }
            // The recognizer may live above the scroll view: walk up from the view under the finger.
            candidate = view.hitTest(recognizer.location(in: view), with: nil)
            while let current = candidate {
                if let scrollView = current as? UIScrollView { return scrollView }
                candidate = current.superview
            }
            return nil
        }
    }
}
