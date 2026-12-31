//
//  ContentView.swift
//  Thoughts
//
//  Created by GLM & Gemini on 12/29/26.
//
//

import SwiftUI
import UIKit

private struct CanvasViewport: Equatable {
    var contentOffset: CGPoint = .zero
    var zoomScale: CGFloat = 1.0
}

/// Freeform zoomable canvas for Thoughts.
/// - Pinch to zoom, drag to pan across a centered world container.
/// - Tap empty canvas to open the inline composer at that canvas point.
/// - Drag a bubble to reposition it; long-press for a bubble-anchored Delete menu.
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase

    @State private var thoughts: [Thought] = []
    @State private var hasLoaded = false
    @State private var isEditing = false
    @State private var draft = ""
    @State private var pendingPosition = CGPoint(x: 2000, y: 2000)
    @State private var editingThoughtID: UUID?
    @State private var viewport = CanvasViewport()
    @State private var keyboardHeight: CGFloat = 0
    @State private var centerRequestID = 0
    @State private var saveTask: Task<Void, Never>?
    @FocusState private var draftFieldFocused: Bool

    private let canvasSize = CGSize(width: 4000, height: 4000)

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Color(uiColor: .systemBackground)
                    .ignoresSafeArea()

                ZoomableCanvasView(
                    thoughts: $thoughts,
                    canvasSize: canvasSize,
                    centerRequestID: centerRequestID,
                    onViewportChange: { newViewport in
                        viewport = newViewport
                    },
                    onCanvasTap: { canvasPoint in
                        if isEditing {
                            commitDraft()
                        } else {
                            startEditing(at: canvasPoint, existingThought: nil)
                        }
                    },
                    onEditThought: { thought in
                        startEditing(at: thought.position, existingThought: thought)
                    },
                    onDeleteThought: { thought in
                        deleteThought(thought)
                    }
                )
                .ignoresSafeArea()

                if isEditing {
                    let screenPoint = composerScreenPoint(in: proxy.size, safeArea: proxy.safeAreaInsets)
                    composer
                        .frame(maxWidth: 320)
                        .position(screenPoint)
                        .transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
                        .zIndex(2)
                }

                if thoughts.isEmpty && !isEditing {
                    hint
                        .zIndex(1)
                }

                topHUD
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .zIndex(3)
            }
            .animation(.easeOut(duration: 0.15), value: isEditing)
        }
        .ignoresSafeArea(.keyboard)
        .onAppear {
            guard !hasLoaded else { return }
            hasLoaded = true
            thoughts = ThoughtStore.load()
        }
        .onChange(of: thoughts) { updated in
            scheduleSave(updated)
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                saveTask?.cancel()
                ThoughtStore.save(thoughts)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillChangeFrameNotification)) { note in
            updateKeyboardHeight(from: note)
        }
        .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
            keyboardHeight = 0
        }
    }

    private var topHUD: some View {
        Button {
            centerRequestID += 1
        } label: {
            Text("\(Int(round(viewport.zoomScale * 100)))%")
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))
        }
        .buttonStyle(.plain)
        .padding(.horizontal, 16)
        .padding(.top, 8)
    }

    /// Inline composer anchored near the tapped canvas location.
    private var composer: some View {
        HStack(spacing: 12) {
            TextField("A short thought…", text: $draft)
                .submitLabel(.done)
                .onSubmit(commitDraft)
                .focused($draftFieldFocused)

            if !draft.isEmpty {
                Button(action: commitDraft) {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color(uiColor: .secondarySystemBackground))
        )
        .onAppear { draftFieldFocused = true }
    }

    /// Empty-state hint, centered. Not tappable, so taps reach the canvas.
    private var hint: some View {
        Text("Tap anywhere to capture a thought")
            .font(.callout)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }

    private func scheduleSave(_ updated: [Thought]) {
        saveTask?.cancel()
        saveTask = Task {
            try? await Task.sleep(nanoseconds: 250_000_000)
            guard !Task.isCancelled else { return }
            ThoughtStore.save(updated)
        }
    }

    private func updateKeyboardHeight(from notification: Notification) {
        guard
            let frame = notification.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect,
            let scene = UIApplication.shared.connectedScenes.first as? UIWindowScene,
            let window = scene.windows.first(where: \.isKeyWindow)
        else { return }

        let converted = window.convert(frame, from: nil)
        keyboardHeight = max(0, window.bounds.maxY - converted.minY)
    }

    private func composerScreenPoint(in size: CGSize, safeArea: EdgeInsets) -> CGPoint {
        let rawX = (pendingPosition.x * viewport.zoomScale) - viewport.contentOffset.x
        let rawY = (pendingPosition.y * viewport.zoomScale) - viewport.contentOffset.y

        let halfWidth: CGFloat = min(160, (size.width - 32) / 2)
        let halfHeight: CGFloat = 28

        let bottomObstacle = max(safeArea.bottom, keyboardHeight)
        let minX = safeArea.leading + 16 + halfWidth
        let maxX = size.width - safeArea.trailing - 16 - halfWidth
        let minY = safeArea.top + 56 + halfHeight
        let maxY = size.height - bottomObstacle - 16 - halfHeight

        return CGPoint(
            x: min(max(rawX, minX), max(minX, maxX)),
            y: min(max(rawY, minY), max(minY, maxY))
        )
    }

    private func startEditing(at canvasPoint: CGPoint, existingThought: Thought?) {
        if let existingThought {
            editingThoughtID = existingThought.id
            draft = existingThought.text
            pendingPosition = existingThought.position
        } else {
            editingThoughtID = nil
            draft = ""
            pendingPosition = clampedCanvasPoint(canvasPoint)
        }
        isEditing = true
        draftFieldFocused = true
    }

    private func commitDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let editingThoughtID, let index = thoughts.firstIndex(where: { $0.id == editingThoughtID }) {
            if text.isEmpty {
                thoughts.remove(at: index)
            } else {
                thoughts[index].text = text
            }
        } else if !text.isEmpty {
            thoughts.append(Thought(text: text, position: pendingPosition))
        }

        editingThoughtID = nil
        draft = ""
        isEditing = false
        draftFieldFocused = false
    }

    private func deleteThought(_ thought: Thought) {
        if editingThoughtID == thought.id {
            editingThoughtID = nil
            draft = ""
            isEditing = false
            draftFieldFocused = false
        }
        thoughts.removeAll { $0.id == thought.id }
    }

    private func clampedCanvasPoint(_ point: CGPoint) -> CGPoint {
        let inset: CGFloat = 120
        return CGPoint(
            x: min(max(point.x, inset), canvasSize.width - inset),
            y: min(max(point.y, inset), canvasSize.height - inset)
        )
    }
}

// MARK: - UIKit Zoomable Canvas

private struct ZoomableCanvasView: UIViewRepresentable {
    @Binding var thoughts: [Thought]
    let canvasSize: CGSize
    let centerRequestID: Int
    let onViewportChange: (CanvasViewport) -> Void
    let onCanvasTap: (CGPoint) -> Void
    let onEditThought: (Thought) -> Void
    let onDeleteThought: (Thought) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> UIScrollView {
        let scrollView = CenteringScrollView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 0.35
        scrollView.maximumZoomScale = 3.0
        scrollView.bouncesZoom = true
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .systemBackground

        let container = CanvasContainerView(frame: CGRect(origin: .zero, size: canvasSize))
        container.backgroundColor = .systemBackground
        scrollView.addSubview(container)
        scrollView.contentSize = canvasSize

        let tapGesture = UITapGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleCanvasTap(_:))
        )
        tapGesture.cancelsTouchesInView = false
        container.addGestureRecognizer(tapGesture)

        context.coordinator.scrollView = scrollView
        context.coordinator.containerView = container
        scrollView.onLayout = { [weak coordinator = context.coordinator] sv in
            coordinator?.handleScrollViewLayout(sv)
        }
        context.coordinator.syncThoughts(thoughts)

        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.syncThoughts(thoughts)

        if context.coordinator.lastCenterRequestID != centerRequestID {
            context.coordinator.lastCenterRequestID = centerRequestID
            context.coordinator.centerCanvas(animated: true)
        }
    }

    private final class CenteringScrollView: UIScrollView {
        var onLayout: ((UIScrollView) -> Void)?

        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?(self)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate {
        var parent: ZoomableCanvasView
        weak var scrollView: UIScrollView?
        weak var containerView: CanvasContainerView?
        var lastCenterRequestID = 0

        private var needsInitialCenter = true
        private var userHasInteracted = false
        private var currentZoomScale: CGFloat = 1.0
        private var bubbleViews: [UUID: ThoughtBubbleView] = [:]

        init(parent: ZoomableCanvasView) {
            self.parent = parent
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            containerView
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            userHasInteracted = true
            needsInitialCenter = false
        }

        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            userHasInteracted = true
            needsInitialCenter = false
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            emitViewport(scrollView)
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            currentZoomScale = scrollView.zoomScale
            emitViewport(scrollView)
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            currentZoomScale = scale
            let rasterScale = scale * effectiveScreenScale(for: scrollView)
            for bubble in bubbleViews.values {
                bubble.updateContentScale(rasterScale)
            }
            emitViewport(scrollView)
        }

        private func effectiveScreenScale(for scrollView: UIScrollView) -> CGFloat {
            let scale = scrollView.window?.windowScene?.screen.scale
                ?? scrollView.traitCollection.displayScale
            return scale > 0 ? scale : 1.0
        }

        func handleScrollViewLayout(_ scrollView: UIScrollView) {
            guard scrollView.bounds.size != .zero else { return }

            if needsInitialCenter && !userHasInteracted {
                let target = centeredOffset(for: scrollView)
                if scrollView.zoomScale != 1.0 {
                    scrollView.zoomScale = 1.0
                }
                if hypot(scrollView.contentOffset.x - target.x, scrollView.contentOffset.y - target.y) > 0.5 {
                    scrollView.contentOffset = target
                }
                DispatchQueue.main.async { [weak self, weak scrollView] in
                    guard let self, let scrollView, self.needsInitialCenter, !self.userHasInteracted else { return }
                    let settled = self.centeredOffset(for: scrollView)
                    if hypot(scrollView.contentOffset.x - settled.x, scrollView.contentOffset.y - settled.y) <= 0.5 {
                        self.needsInitialCenter = false
                    } else {
                        scrollView.contentOffset = settled
                    }
                    self.emitViewport(scrollView)
                }
            }

            emitViewport(scrollView)
        }

        private func centeredOffset(for scrollView: UIScrollView) -> CGPoint {
            let offsetX = max(0, (parent.canvasSize.width - scrollView.bounds.width) / 2)
            let offsetY = max(0, (parent.canvasSize.height - scrollView.bounds.height) / 2)
            return CGPoint(x: offsetX, y: offsetY)
        }

        private func emitViewport(_ scrollView: UIScrollView) {
            parent.onViewportChange(
                CanvasViewport(
                    contentOffset: scrollView.contentOffset,
                    zoomScale: scrollView.zoomScale
                )
            )
        }

        func centerCanvas(animated: Bool) {
            guard let scrollView else { return }
            needsInitialCenter = false
            let targetOffset = centeredOffset(for: scrollView)

            let applyScaleAndFinish = {
                let rasterScale = 1.0 * self.effectiveScreenScale(for: scrollView)
                self.currentZoomScale = 1.0
                for bubble in self.bubbleViews.values {
                    bubble.updateContentScale(rasterScale)
                }
                self.emitViewport(scrollView)
            }

            if animated {
                UIView.animate(withDuration: 0.25, delay: 0, options: [.curveEaseOut]) {
                    scrollView.zoomScale = 1.0
                    scrollView.contentOffset = targetOffset
                } completion: { _ in
                    applyScaleAndFinish()
                }
            } else {
                scrollView.zoomScale = 1.0
                scrollView.contentOffset = targetOffset
                applyScaleAndFinish()
            }
        }

        @objc func handleCanvasTap(_ gesture: UITapGestureRecognizer) {
            guard let containerView else { return }
            let location = gesture.location(in: containerView)
            if containerView.hitTest(location, with: nil) is ThoughtBubbleView {
                return
            }
            parent.onCanvasTap(location)
        }

        func syncThoughts(_ thoughts: [Thought]) {
            guard let containerView else { return }
            let activeIDs = Set(thoughts.map(\.id))

            for (id, view) in bubbleViews where !activeIDs.contains(id) {
                view.removeFromSuperview()
                bubbleViews.removeValue(forKey: id)
            }

            let activeZoomScale = scrollView?.zoomScale ?? currentZoomScale
            let rasterScale = activeZoomScale * (scrollView.map(effectiveScreenScale(for:)) ?? 1.0)

            for thought in thoughts {
                let bubble: ThoughtBubbleView
                if let existing = bubbleViews[thought.id] {
                    bubble = existing
                } else {
                    bubble = ThoughtBubbleView()
                    bubble.onTap = { [weak self] id in
                        guard let self, let current = self.parent.thoughts.first(where: { $0.id == id }) else { return }
                        self.parent.onEditThought(current)
                    }
                    bubble.onDelete = { [weak self] id in
                        guard let self, let current = self.parent.thoughts.first(where: { $0.id == id }) else { return }
                        self.parent.onDeleteThought(current)
                    }
                    bubble.onPositionChanged = { [weak self] id, newPosition in
                        guard let self, let idx = self.parent.thoughts.firstIndex(where: { $0.id == id }) else { return }
                        self.parent.thoughts[idx].position = newPosition
                    }
                    containerView.addSubview(bubble)
                    bubbleViews[thought.id] = bubble
                }

                bubble.configure(with: thought)
                bubble.updateContentScale(rasterScale)
            }
        }
    }
}

private final class CanvasContainerView: UIView {}

// MARK: - Bubble View with Anchored Context Menu & Drag

private final class ThoughtBubbleView: UIView, UIContextMenuInteractionDelegate {
    var onTap: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onPositionChanged: ((UUID, CGPoint) -> Void)?

    private var thoughtID: UUID?
    private let label = UILabel()
    private var dragStartCenter: CGPoint = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous

        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = .label
        addSubview(label)

        let interaction = UIContextMenuInteraction(delegate: self)
        addInteraction(interaction)

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        addGestureRecognizer(pan)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(with thought: Thought) {
        thoughtID = thought.id
        label.text = thought.text

        let horizontalPadding: CGFloat = 32
        let verticalPadding: CGFloat = 20
        let maxBubbleWidth: CGFloat = 300
        let textSize = label.sizeThatFits(CGSize(width: maxBubbleWidth - horizontalPadding, height: .greatestFiniteMagnitude))

        let width = max(64, ceil(textSize.width + horizontalPadding))
        let height = max(40, ceil(textSize.height + verticalPadding))

        bounds = CGRect(origin: .zero, size: CGSize(width: width, height: height))
        label.frame = CGRect(
            x: 16,
            y: 10,
            width: width - horizontalPadding,
            height: height - verticalPadding
        )
        center = thought.position
    }

    func updateContentScale(_ scale: CGFloat) {
        let clampedScale = max(1.0, scale)
        contentScaleFactor = clampedScale
        label.contentScaleFactor = clampedScale
        for subview in subviews {
            subview.contentScaleFactor = clampedScale
            subview.setNeedsDisplay()
        }
        setNeedsDisplay()
    }

    @objc private func handleTap() {
        guard let thoughtID else { return }
        onTap?(thoughtID)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard let superview, let thoughtID else { return }
        let translation = gesture.translation(in: superview)

        switch gesture.state {
        case .began:
            dragStartCenter = center
            superview.bringSubviewToFront(self)
        case .changed:
            center = CGPoint(x: dragStartCenter.x + translation.x, y: dragStartCenter.y + translation.y)
        case .ended, .cancelled:
            onPositionChanged?(thoughtID, center)
        default:
            break
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let thoughtID else { return nil }
        return UIContextMenuConfiguration(identifier: thoughtID as NSCopying, previewProvider: nil) { [weak self] _ in
            let delete = UIAction(
                title: "Delete",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { _ in
                self?.onDelete?(thoughtID)
            }
            return UIMenu(children: [delete])
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: bounds, cornerRadius: 16)
        return UITargetedPreview(view: self, parameters: parameters)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
