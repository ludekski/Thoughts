//
//  ContentView.swift
//  Thoughts
//
//  Created by GLM & Gemini & Devin on 12/29/26.
//
//

import SwiftUI
import UIKit

// MARK: - Tunable Grouping Constants

/// Maximum edge-to-edge gap (in canvas points) between bubbles to cluster into a flat group.
private let groupEdgeDistanceThreshold: CGFloat = 96

/// Extra radial padding (in canvas points) added outside the farthest member bubble's edge.
private let groupCirclePadding: CGFloat = 28

/// Hold duration required on the bottom-left button to toggle grouping mode.
private let groupButtonLongPressDuration: TimeInterval = 0.45

private struct CanvasViewport: Equatable {
    var contentOffset: CGPoint = .zero
    var zoomScale: CGFloat = 1.0
}

private final class BubbleIndicatorController {
    weak var view: BubbleIndicatorView?
}

/// Freeform zoomable canvas for Thoughts.
/// - Pinch to zoom, drag to pan across a centered world container.
/// - Tap empty canvas to open the inline composer at that canvas point.
/// - Drag a bubble to reposition it; long-press for Seal/Unseal and Delete.
/// - Tap the bottom-left button to enter/exit grouping mode.
struct ContentView: View {
    @Environment(\.scenePhase) private var scenePhase

    @State private var thoughts: [Thought] = []
    @State private var hasLoaded = false
    @State private var isEditing = false
    @State private var isGroupingMode = false
    @State private var isHapticsEnabled = true
    @State private var draft = ""
    @State private var pendingPosition = CGPoint(x: 2000, y: 2000)
    @State private var editingThoughtID: UUID?
    @State private var viewport = CanvasViewport()
    @State private var keyboardHeight: CGFloat = 0
    @State private var centerRequestID = 0
    @State private var copyFeedbackToken = 0
    @State private var saveTask: Task<Void, Never>?
    @State private var indicatorController = BubbleIndicatorController()
    @FocusState private var draftFieldFocused: Bool

    private let canvasSize = CGSize(width: 4000, height: 4000)

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Color(uiColor: .systemBackground)
                    .ignoresSafeArea()

                ZoomableCanvasView(
                    thoughts: $thoughts,
                    editingThoughtID: $editingThoughtID,
                    isGroupingMode: isGroupingMode,
                    isHapticsEnabled: isHapticsEnabled,
                    canvasSize: canvasSize,
                    centerRequestID: centerRequestID,
                    indicatorController: indicatorController,
                    onViewportChange: { newViewport in
                        viewport = newViewport
                    },
                    onCanvasTap: { canvasPoint in
                        if editingThoughtID != nil {
                            UIApplication.shared.sendAction(
                                #selector(UIResponder.resignFirstResponder),
                                to: nil,
                                from: nil,
                                for: nil
                            )
                            editingThoughtID = nil
                        } else if isEditing {
                            commitDraft()
                        } else {
                            startEditing(at: canvasPoint)
                        }
                    },
                    onCommitThoughtEdit: { thoughtID, text in
                        commitThoughtEdit(id: thoughtID, text: text)
                    },
                    onToggleSeal: { thought in
                        toggleSeal(thought)
                    },
                    onDeleteThought: { thought in
                        deleteThought(thought)
                    },
                    onDuplicateThought: { thought in
                        duplicateThought(thought)
                    },
                    onCopyThought: { _ in
                        copyFeedbackToken += 1
                    }
                )
                .ignoresSafeArea()

                if isEditing && editingThoughtID == nil {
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

                bottomLeftHUD
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .zIndex(3)

                topLeftHUD
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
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
        BubbleIndicatorRepresentable(
            controller: indicatorController,
            zoomScale: viewport.zoomScale,
            copyFeedbackToken: copyFeedbackToken,
            onTap: {
                centerRequestID += 1
            }
        )
        .frame(width: 60, height: 60)
        .accessibilityLabel("Zoom \(Int(round(viewport.zoomScale * 100))) percent. Tap to center canvas.")
        .padding(.horizontal, 12)
        .padding(.top, 4)
    }

    private var bottomLeftHUD: some View {
        GroupingButtonRepresentable(
            isActive: isGroupingMode,
            onToggleGrouping: {
                toggleGroupingMode()
            }
        )
        .frame(width: 44, height: 44)
        .accessibilityLabel(isGroupingMode ? "Grouping mode active. Long press to exit." : "Grouping mode. Long press to activate.")
        .padding(.leading, 16)
        .padding(.bottom, 16)
    }

    private func toggleGroupingMode() {
        let nextActive = !isGroupingMode
        isGroupingMode = nextActive

        if nextActive {
            // Evaluate flat proximity clustering on entry; never auto-regroup outside grouping mode.
            let sizeByID = Dictionary(uniqueKeysWithValues: thoughts.map { ($0.id, estimatedBubbleSize(for: $0.text)) })
            let clustered = computeFlatClusters(
                for: thoughts,
                threshold: groupEdgeDistanceThreshold
            ) { id in
                sizeByID[id] ?? CGSize(width: 120, height: 44)
            }
            thoughts = clustered
            ThoughtStore.save(thoughts)
        }
    }

    private var topLeftHUD: some View {
        HapticsButtonRepresentable(
            isEnabled: isHapticsEnabled,
            onToggleHaptics: {
                isHapticsEnabled.toggle()
            }
        )
        .frame(width: 48, height: 48)
        .accessibilityLabel(isHapticsEnabled ? "Haptics enabled. Tap to turn off." : "Haptics off. Tap to turn on.")
        .padding(.leading, 16)
        .padding(.top, 10)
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

    private func startEditing(at canvasPoint: CGPoint) {
        editingThoughtID = nil
        draft = ""
        pendingPosition = clampedCanvasPoint(canvasPoint)
        isEditing = true
        draftFieldFocused = true
    }

    private func commitDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            thoughts.append(Thought(text: text, position: pendingPosition))
        }

        editingThoughtID = nil
        draft = ""
        isEditing = false
        draftFieldFocused = false
    }

    private func commitThoughtEdit(id: UUID, text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let index = thoughts.firstIndex(where: { $0.id == id }) {
            if trimmed.isEmpty {
                thoughts.remove(at: index)
            } else {
                thoughts[index].text = trimmed
            }
        }
        if editingThoughtID == id {
            editingThoughtID = nil
        }
    }

    private func toggleSeal(_ thought: Thought) {
        guard let index = thoughts.firstIndex(where: { $0.id == thought.id }) else { return }
        let nextSealed = !thoughts[index].isSealed
        thoughts[index].isSealed = nextSealed
        if nextSealed && editingThoughtID == thought.id {
            editingThoughtID = nil
            draft = ""
            isEditing = false
            draftFieldFocused = false
        }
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

    private func duplicateThought(_ thought: Thought) {
        let offset: CGFloat = 36
        let copyPosition = clampedCanvasPoint(
            CGPoint(x: thought.position.x + offset, y: thought.position.y + offset)
        )
        let copy = Thought(
            text: thought.text,
            position: copyPosition,
            isSealed: false,
            groupID: nil
        )
        thoughts.append(copy)
    }

    private func clampedCanvasPoint(_ point: CGPoint) -> CGPoint {
        let inset: CGFloat = 120
        return CGPoint(
            x: min(max(point.x, inset), canvasSize.width - inset),
            y: min(max(point.y, inset), canvasSize.height - inset)
        )
    }
}

// MARK: - Flat Clustering Helpers

/// Edge-to-edge (AABB gap) distance between two bubbles, 0 when their frames touch or overlap.
private func bubbleEdgeDistance(
    centerA: CGPoint,
    sizeA: CGSize,
    centerB: CGPoint,
    sizeB: CGSize
) -> CGFloat {
    let gapX = max(0, abs(centerA.x - centerB.x) - (sizeA.width + sizeB.width) * 0.5)
    let gapY = max(0, abs(centerA.y - centerB.y) - (sizeA.height + sizeB.height) * 0.5)
    return hypot(gapX, gapY)
}

/// Approximates a bubble's rendered bounds from its text using the same layout metrics as ThoughtBubbleView.
private func estimatedBubbleSize(for text: String) -> CGSize {
    let font = UIFont.preferredFont(forTextStyle: .body)
    let maxTextWidth: CGFloat = 300 - 32
    let measured = (text as NSString).boundingRect(
        with: CGSize(width: maxTextWidth, height: .greatestFiniteMagnitude),
        options: [.usesLineFragmentOrigin, .usesFontLeading],
        attributes: [.font: font],
        context: nil
    )
    return CGSize(
        width: max(64, ceil(measured.width + 32)),
        height: max(40, ceil(measured.height + 20))
    )
}

private func computeFlatClusters(
    for thoughts: [Thought],
    threshold: CGFloat,
    sizeProvider: (UUID) -> CGSize
) -> [Thought] {
    let count = thoughts.count
    guard count > 0 else { return thoughts }

    var visited = Array(repeating: false, count: count)
    var updated = thoughts
    for i in updated.indices {
        updated[i].groupID = nil
    }

    for i in 0..<count where !visited[i] {
        var queue = [i]
        visited[i] = true
        var component = [i]

        while !queue.isEmpty {
            let current = queue.removeFirst()
            let pCurrent = thoughts[current].position
            let sizeCurrent = sizeProvider(thoughts[current].id)
            for j in 0..<count where !visited[j] {
                let gap = bubbleEdgeDistance(
                    centerA: pCurrent,
                    sizeA: sizeCurrent,
                    centerB: thoughts[j].position,
                    sizeB: sizeProvider(thoughts[j].id)
                )
                if gap <= threshold {
                    visited[j] = true
                    queue.append(j)
                    component.append(j)
                }
            }
        }

        if component.count >= 2 {
            let groupID = UUID()
            for idx in component {
                updated[idx].groupID = groupID
            }
        }
    }

    return updated
}

// MARK: - Grouping Mode Button (Bottom-Left)

private struct GroupingButtonRepresentable: UIViewRepresentable {
    let isActive: Bool
    let onToggleGrouping: () -> Void

    func makeUIView(context: Context) -> GroupingModeButtonView {
        let view = GroupingModeButtonView()
        view.onToggleGrouping = onToggleGrouping
        return view
    }

    func updateUIView(_ uiView: GroupingModeButtonView, context: Context) {
        uiView.onToggleGrouping = onToggleGrouping
        uiView.setGroupingActive(isActive)
    }
}

private final class GroupingModeButtonView: UIView {
    var onToggleGrouping: (() -> Void)?

    private let sphereDiameter: CGFloat = 38
    private let sphereLayer = CALayer()
    private let glassGradientLayer = CAGradientLayer()
    private let outlineLayer = CAShapeLayer()
    private let highlightLayer = CAShapeLayer()

    private var isGroupingActive = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        isUserInteractionEnabled = true

        setupLayers()
        applyColors()

        let tapRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tapRecognizer.cancelsTouchesInView = false
        addGestureRecognizer(tapRecognizer)

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.applyColors()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @available(iOS, introduced: 13.0, deprecated: 17.0, message: "Use registerForTraitChanges on iOS 17+")
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyColors()
        }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: 48, height: 48)
    }

    private func setupLayers() {
        sphereLayer.masksToBounds = false
        layer.addSublayer(sphereLayer)

        glassGradientLayer.type = .radial
        glassGradientLayer.startPoint = CGPoint(x: 0.45, y: 0.35)
        glassGradientLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        glassGradientLayer.cornerCurve = .continuous
        sphereLayer.addSublayer(glassGradientLayer)

        outlineLayer.fillColor = UIColor.clear.cgColor
        outlineLayer.lineCap = .round
        sphereLayer.addSublayer(outlineLayer)

        highlightLayer.fillColor = UIColor.clear.cgColor
        highlightLayer.lineCap = .round
        highlightLayer.lineJoin = .round
        sphereLayer.addSublayer(highlightLayer)
    }

    private func applyColors() {
        let labelColor = UIColor.label.resolvedColor(with: traitCollection)
        let bgColor = UIColor.systemBackground.resolvedColor(with: traitCollection)
        let secondaryBg = UIColor.secondarySystemBackground.resolvedColor(with: traitCollection)

        let outlineAlpha: CGFloat = isGroupingActive ? 0.96 : 0.24
        outlineLayer.strokeColor = labelColor.withAlphaComponent(outlineAlpha).cgColor
        outlineLayer.lineWidth = isGroupingActive ? 2.6 : 1.6

        highlightLayer.strokeColor = labelColor.withAlphaComponent(isGroupingActive ? 0.95 : 0.45).cgColor
        highlightLayer.fillColor = highlightLayer.strokeColor

        glassGradientLayer.colors = [
            bgColor.withAlphaComponent(0.55).cgColor,
            secondaryBg.withAlphaComponent(0.28).cgColor,
            labelColor.withAlphaComponent(0.10).cgColor
        ]
        glassGradientLayer.locations = [0.0, 0.55, 1.0]

        sphereLayer.shadowColor = labelColor.cgColor
        sphereLayer.shadowOpacity = isGroupingActive ? 0.22 : 0.12
        sphereLayer.shadowRadius = isGroupingActive ? 6 : 5
    }

    func setGroupingActive(_ active: Bool) {
        guard isGroupingActive != active else { return }
        isGroupingActive = active
        applyColors()
        updateAppearance()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateAppearance()
    }

    private func updateAppearance() {
        guard bounds.width > 0, bounds.height > 0 else { return }

        let radius = sphereDiameter * 0.5
        let sphereRect = CGRect(
            x: (bounds.width - sphereDiameter) * 0.5,
            y: (bounds.height - sphereDiameter) * 0.5,
            width: sphereDiameter,
            height: sphereDiameter
        )
        let localBounds = CGRect(origin: .zero, size: sphereRect.size)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        sphereLayer.frame = sphereRect
        sphereLayer.cornerRadius = radius
        sphereLayer.shadowPath = UIBezierPath(ovalIn: localBounds).cgPath
        sphereLayer.shadowOffset = CGSize(width: 0, height: 2.0)

        glassGradientLayer.frame = localBounds
        glassGradientLayer.cornerRadius = radius

        let inset = outlineLayer.lineWidth * 0.5
        outlineLayer.frame = localBounds
        outlineLayer.path = UIBezierPath(ovalIn: localBounds.insetBy(dx: inset, dy: inset)).cgPath

        let dotRadius = max(2.2, radius * 0.13)
        let leftCenter = CGPoint(x: radius - radius * 0.22, y: radius - radius * 0.14)
        let rightCenter = CGPoint(x: radius + radius * 0.22, y: radius + radius * 0.10)
        let dotsPath = UIBezierPath()
        dotsPath.move(to: CGPoint(x: leftCenter.x + dotRadius, y: leftCenter.y))
        dotsPath.addArc(withCenter: leftCenter, radius: dotRadius, startAngle: 0, endAngle: .pi * 2, clockwise: true)
        dotsPath.move(to: CGPoint(x: rightCenter.x + dotRadius * 0.85, y: rightCenter.y))
        dotsPath.addArc(withCenter: rightCenter, radius: dotRadius * 0.85, startAngle: 0, endAngle: .pi * 2, clockwise: true)
        highlightLayer.frame = localBounds
        highlightLayer.path = dotsPath.cgPath

        CATransaction.commit()
    }

    @objc private func handleTap() {
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        UIView.animate(withDuration: 0.1, animations: {
            self.sphereLayer.transform = CATransform3DMakeScale(0.92, 0.92, 1.0)
        }, completion: { _ in
            UIView.animate(withDuration: 0.14) {
                self.sphereLayer.transform = CATransform3DIdentity
            }
        })
        onToggleGrouping?()
    }
}

// MARK: - Haptics Toggle Button (Top-Left)

private struct HapticsButtonRepresentable: UIViewRepresentable {
    let isEnabled: Bool
    let onToggleHaptics: () -> Void

    func makeUIView(context: Context) -> HapticsToggleButtonView {
        let view = HapticsToggleButtonView()
        view.onToggleHaptics = onToggleHaptics
        return view
    }

    func updateUIView(_ uiView: HapticsToggleButtonView, context: Context) {
        uiView.onToggleHaptics = onToggleHaptics
        uiView.setHapticsEnabled(isEnabled)
    }
}

private final class HapticsToggleButtonView: UIView {
    var onToggleHaptics: (() -> Void)?

    private let sphereDiameter: CGFloat = 34
    private let sphereLayer = CALayer()
    private let glassGradientLayer = CAGradientLayer()
    private let outlineLayer = CAShapeLayer()
    private let arcsLayer = CAShapeLayer()

    private var isHapticsEnabled = true

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false
        clipsToBounds = false
        isUserInteractionEnabled = true

        setupLayers()
        applyColors()

        let tapRecognizer = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tapRecognizer.cancelsTouchesInView = false
        addGestureRecognizer(tapRecognizer)

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.applyColors()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @available(iOS, introduced: 13.0, deprecated: 17.0, message: "Use registerForTraitChanges on iOS 17+")
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyColors()
        }
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: 48, height: 48)
    }

    private func setupLayers() {
        sphereLayer.masksToBounds = false
        layer.addSublayer(sphereLayer)

        glassGradientLayer.type = .radial
        glassGradientLayer.startPoint = CGPoint(x: 0.45, y: 0.35)
        glassGradientLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        glassGradientLayer.cornerCurve = .continuous
        sphereLayer.addSublayer(glassGradientLayer)

        outlineLayer.fillColor = UIColor.clear.cgColor
        outlineLayer.lineCap = .round
        sphereLayer.addSublayer(outlineLayer)

        arcsLayer.fillColor = UIColor.clear.cgColor
        arcsLayer.lineCap = .round
        arcsLayer.lineJoin = .round
        layer.addSublayer(arcsLayer)
    }

    private func applyColors() {
        let labelColor = UIColor.label.resolvedColor(with: traitCollection)
        let bgColor = UIColor.systemBackground.resolvedColor(with: traitCollection)
        let secondaryBg = UIColor.secondarySystemBackground.resolvedColor(with: traitCollection)

        // Plain circle outline at normal opacity when off; slightly crisper when on.
        outlineLayer.strokeColor = labelColor.withAlphaComponent(isHapticsEnabled ? 0.65 : 0.24).cgColor
        outlineLayer.lineWidth = isHapticsEnabled ? 2.0 : 1.6

        arcsLayer.strokeColor = labelColor.withAlphaComponent(0.88).cgColor
        arcsLayer.lineWidth = 1.75
        arcsLayer.isHidden = !isHapticsEnabled

        glassGradientLayer.colors = [
            bgColor.withAlphaComponent(0.55).cgColor,
            secondaryBg.withAlphaComponent(0.28).cgColor,
            labelColor.withAlphaComponent(0.10).cgColor
        ]
        glassGradientLayer.locations = [0.0, 0.55, 1.0]

        sphereLayer.shadowColor = labelColor.cgColor
        sphereLayer.shadowOpacity = isHapticsEnabled ? 0.16 : 0.12
        sphereLayer.shadowRadius = 5
    }

    func setHapticsEnabled(_ enabled: Bool) {
        guard isHapticsEnabled != enabled else { return }
        isHapticsEnabled = enabled
        applyColors()
        updateAppearance()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateAppearance()
    }

    private func updateAppearance() {
        guard bounds.width > 0, bounds.height > 0 else { return }

        let radius = sphereDiameter * 0.5
        let sphereRect = CGRect(
            x: (bounds.width - sphereDiameter) * 0.5 - 2,
            y: (bounds.height - sphereDiameter) * 0.5,
            width: sphereDiameter,
            height: sphereDiameter
        )
        let localBounds = CGRect(origin: .zero, size: sphereRect.size)

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        sphereLayer.frame = sphereRect
        sphereLayer.cornerRadius = radius
        sphereLayer.shadowPath = UIBezierPath(ovalIn: localBounds).cgPath
        sphereLayer.shadowOffset = CGSize(width: 0, height: 2.0)

        glassGradientLayer.frame = localBounds
        glassGradientLayer.cornerRadius = radius

        let inset = outlineLayer.lineWidth * 0.5
        outlineLayer.frame = localBounds
        outlineLayer.path = UIBezierPath(ovalIn: localBounds.insetBy(dx: inset, dy: inset)).cgPath

        arcsLayer.frame = bounds
        arcsLayer.isHidden = !isHapticsEnabled
        if isHapticsEnabled {
            let center = CGPoint(x: sphereRect.midX, y: sphereRect.midY)
            let span: CGFloat = .pi * 0.22
            let radii: [CGFloat] = [radius + 4.5, radius + 8.5]
            let path = UIBezierPath()

            for r in radii {
                // Right side (2 arcs)
                path.move(to: CGPoint(x: center.x + cos(-span) * r, y: center.y + sin(-span) * r))
                path.addArc(withCenter: center, radius: r, startAngle: -span, endAngle: span, clockwise: true)

                // Left side (2 arcs)
                let leftCenterAngle = CGFloat.pi
                path.move(to: CGPoint(x: center.x + cos(leftCenterAngle - span) * r, y: center.y + sin(leftCenterAngle - span) * r))
                path.addArc(
                    withCenter: center,
                    radius: r,
                    startAngle: leftCenterAngle - span,
                    endAngle: leftCenterAngle + span,
                    clockwise: true
                )
            }
            arcsLayer.path = path.cgPath
        } else {
            arcsLayer.path = nil
        }

        CATransaction.commit()
    }

    @objc private func handleTap() {
        let nextEnabled = !isHapticsEnabled
        if nextEnabled {
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        }
        UIView.animate(withDuration: 0.1, animations: {
            self.sphereLayer.transform = CATransform3DMakeScale(0.92, 0.92, 1.0)
            self.arcsLayer.transform = CATransform3DMakeScale(0.92, 0.92, 1.0)
        }, completion: { _ in
            UIView.animate(withDuration: 0.14) {
                self.sphereLayer.transform = CATransform3DIdentity
                self.arcsLayer.transform = CATransform3DIdentity
            }
        })
        onToggleHaptics?()
    }
}

// MARK: - Vector Bubble Indicator

private struct BubbleIndicatorRepresentable: UIViewRepresentable {
    let controller: BubbleIndicatorController
    let zoomScale: CGFloat
    let copyFeedbackToken: Int
    let onTap: () -> Void

    func makeUIView(context: Context) -> BubbleIndicatorView {
        let view = BubbleIndicatorView()
        view.onTap = onTap
        controller.view = view
        context.coordinator.lastCopyToken = copyFeedbackToken
        return view
    }

    func updateUIView(_ uiView: BubbleIndicatorView, context: Context) {
        controller.view = uiView
        uiView.onTap = onTap
        uiView.setZoomScale(zoomScale)

        if context.coordinator.lastCopyToken != copyFeedbackToken {
            context.coordinator.lastCopyToken = copyFeedbackToken
            uiView.showCopyConfirmation()
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var lastCopyToken = 0
    }
}

private final class BubbleIndicatorView: UIView {
    var onTap: (() -> Void)?

    private let baseDiameter: CGFloat = 36
    private let sphereLayer = CALayer()
    private let glassGradientLayer = CAGradientLayer()
    private let outlineLayer = CAShapeLayer()
    private let highlightLayer = CAShapeLayer()

    private var currentZoomScale: CGFloat = 1.0
    private var normalizedOffset: CGPoint = .zero
    private var smoothedAngle: CGFloat = -CGFloat.pi * 0.75
    private var copyResetWorkItem: DispatchWorkItem?
    private var currentSphereDiameter: CGFloat = 36
    private var lastCheckmarkDiameter: CGFloat = -1
    private var checkmarkBaseTransform: CGAffineTransform = .identity

    private let checkmarkView: UIImageView = {
        let config = UIImage.SymbolConfiguration(pointSize: 28, weight: .medium)
        let imageView = UIImageView(image: UIImage(systemName: "checkmark.circle", withConfiguration: config))
        imageView.tintColor = .label
        imageView.contentMode = .scaleAspectFit
        imageView.alpha = 0
        imageView.transform = CGAffineTransform(scaleX: 0.86, y: 0.86)
        return imageView
    }()

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .clear
        isOpaque = false

        setupLayers()
        addSubview(checkmarkView)
        applyColors()

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        addGestureRecognizer(tap)

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.applyColors()
            }
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @available(iOS, introduced: 13.0, deprecated: 17.0, message: "Use registerForTraitChanges on iOS 17+")
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyColors()
        }
    }

    private func setupLayers() {
        sphereLayer.masksToBounds = false
        layer.addSublayer(sphereLayer)

        glassGradientLayer.type = .radial
        glassGradientLayer.startPoint = CGPoint(x: 0.5, y: 0.5)
        glassGradientLayer.endPoint = CGPoint(x: 1.0, y: 1.0)
        glassGradientLayer.cornerCurve = .continuous
        sphereLayer.addSublayer(glassGradientLayer)

        outlineLayer.fillColor = UIColor.clear.cgColor
        outlineLayer.lineWidth = 2.4
        outlineLayer.lineCap = .round
        sphereLayer.addSublayer(outlineLayer)

        highlightLayer.fillColor = UIColor.clear.cgColor
        highlightLayer.lineCap = .round
        highlightLayer.lineJoin = .round
        sphereLayer.addSublayer(highlightLayer)
    }

    private func applyColors() {
        let labelColor = UIColor.label.resolvedColor(with: traitCollection)

        outlineLayer.strokeColor = labelColor.withAlphaComponent(0.88).cgColor
        highlightLayer.strokeColor = labelColor.withAlphaComponent(0.92).cgColor

        let topLight = UIColor.systemBackground.resolvedColor(with: traitCollection).withAlphaComponent(0.55).cgColor
        let midGlass = UIColor.secondarySystemBackground.resolvedColor(with: traitCollection).withAlphaComponent(0.28).cgColor
        let edgeShade = labelColor.withAlphaComponent(0.10).cgColor
        glassGradientLayer.colors = [topLight, midGlass, edgeShade]
        glassGradientLayer.locations = [0.0, 0.55, 1.0]

        sphereLayer.shadowColor = labelColor.cgColor
        sphereLayer.shadowOpacity = 0.14
        sphereLayer.shadowRadius = 5
    }

    func setZoomScale(_ scale: CGFloat) {
        currentZoomScale = max(0.01, scale)
        updateAppearance()
    }

    func update(zoomScale: CGFloat, contentOffset: CGPoint, viewportSize: CGSize, contentSize: CGSize) {
        currentZoomScale = max(0.01, zoomScale)

        guard viewportSize.width > 0, viewportSize.height > 0, contentSize.width > 0, contentSize.height > 0 else {
            normalizedOffset = .zero
            updateAppearance()
            return
        }

        let centerX = contentOffset.x + viewportSize.width * 0.5
        let centerY = contentOffset.y + viewportSize.height * 0.5
        let normX = min(max(((centerX / contentSize.width) * 2.0) - 1.0, -1.0), 1.0)
        let normY = min(max(((centerY / contentSize.height) * 2.0) - 1.0, -1.0), 1.0)

        normalizedOffset = CGPoint(x: normX, y: normY)
        updateAppearance()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        checkmarkView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        updateAppearance()
    }

    private func shortestAngleDelta(from: CGFloat, to: CGFloat) -> CGFloat {
        let twoPi = CGFloat.pi * 2.0
        var delta = (to - from).truncatingRemainder(dividingBy: twoPi)
        if delta > .pi { delta -= twoPi }
        if delta < -.pi { delta += twoPi }
        return delta
    }

    private func smoothstep(_ edge0: CGFloat, _ edge1: CGFloat, _ x: CGFloat) -> CGFloat {
        let t = min(max((x - edge0) / max(0.0001, edge1 - edge0), 0.0), 1.0)
        return t * t * (3.0 - 2.0 * t)
    }

    private func updateAppearance() {
        guard bounds.width > 0, bounds.height > 0 else { return }

        let zoomFactor = min(max(sqrt(currentZoomScale), 0.5), 1.5)
        let diameter = baseDiameter * zoomFactor
        let radius = diameter * 0.5
        currentSphereDiameter = diameter
        updateCheckmarkSize(for: diameter)
        checkmarkView.center = sphereLayer.position

        let sphereRect = CGRect(
            x: (bounds.width - diameter) * 0.5,
            y: (bounds.height - diameter) * 0.5,
            width: diameter,
            height: diameter
        )

        CATransaction.begin()
        CATransaction.setDisableActions(true)

        sphereLayer.frame = sphereRect
        sphereLayer.cornerRadius = radius
        if copyResetWorkItem == nil {
            sphereLayer.opacity = 1
        }
        sphereLayer.shadowPath = UIBezierPath(ovalIn: CGRect(origin: .zero, size: sphereRect.size)).cgPath

        var perspective = CATransform3DIdentity
        perspective.m34 = -1.0 / 260.0
        let tiltX = -normalizedOffset.y * 0.24
        let tiltY = normalizedOffset.x * 0.24
        sphereLayer.transform = CATransform3DRotate(
            CATransform3DRotate(perspective, tiltX, 1, 0, 0),
            tiltY,
            0,
            1,
            0
        )

        glassGradientLayer.frame = CGRect(origin: .zero, size: sphereRect.size)
        glassGradientLayer.cornerRadius = radius

        let inset = outlineLayer.lineWidth * 0.5
        outlineLayer.frame = CGRect(origin: .zero, size: sphereRect.size)
        outlineLayer.path = UIBezierPath(
            ovalIn: CGRect(origin: .zero, size: sphereRect.size).insetBy(dx: inset, dy: inset)
        ).cgPath

        let magnitude = min(1.0, hypot(normalizedOffset.x, normalizedOffset.y) / sqrt(2.0))
        let morph = smoothstep(0.0, 0.85, magnitude)

        if magnitude > 0.02 {
            let targetAngle = atan2(normalizedOffset.y, normalizedOffset.x)
            smoothedAngle += shortestAngleDelta(from: smoothedAngle, to: targetAngle) * 0.35
        }

        let maxTravel = max(0, radius * 0.24)
        let travelCenter = CGPoint(
            x: radius + normalizedOffset.x * maxTravel,
            y: radius + normalizedOffset.y * maxTravel
        )

        let dotDiameter = max(5.0, radius * 0.28)
        let arcRadius = max(0.5, radius * 0.52 * morph)
        let arcSpan = max(0.001, CGFloat.pi * 0.44 * morph)
        let arcCenter = CGPoint(
            x: travelCenter.x - cos(smoothedAngle) * arcRadius * 0.45,
            y: travelCenter.y - sin(smoothedAngle) * arcRadius * 0.45
        )

        highlightLayer.frame = CGRect(origin: .zero, size: sphereRect.size)
        highlightLayer.lineWidth = dotDiameter + (2.4 - dotDiameter) * morph
        highlightLayer.path = UIBezierPath(
            arcCenter: arcCenter,
            radius: arcRadius,
            startAngle: smoothedAngle - arcSpan * 0.5,
            endAngle: smoothedAngle + arcSpan * 0.5,
            clockwise: true
        ).cgPath

        let gradX = min(max(0.5 + normalizedOffset.x * 0.26, 0.24), 0.76)
        let gradY = min(max(0.5 + normalizedOffset.y * 0.26, 0.24), 0.76)
        glassGradientLayer.startPoint = CGPoint(x: gradX, y: gradY)
        sphereLayer.shadowOffset = CGSize(width: -normalizedOffset.x * 2.8, height: 2.0 - normalizedOffset.y * 2.0)

        CATransaction.commit()
    }

    private func updateCheckmarkSize(for diameter: CGFloat) {
        let quantized = (diameter * 2).rounded() / 2
        if abs(quantized - lastCheckmarkDiameter) >= 0.5 {
            lastCheckmarkDiameter = quantized
            // Render large and scale down via transform so the glyph stays crisp at every zoom.
            let config = UIImage.SymbolConfiguration(pointSize: 64, weight: .regular)
            checkmarkView.image = UIImage(systemName: "checkmark.circle", withConfiguration: config)
            checkmarkView.sizeToFit()
        }

        let screenScale = window?.windowScene?.screen.scale ?? traitCollection.displayScale
        checkmarkView.layer.contentsScale = max(1.0, screenScale)

        // `checkmark.circle` glyph bounds sit slightly inside the image's alignment rect;
        // match the outer ring to `diameter` (minus half of `outlineLayer.lineWidth` if hugging inside).
        let symbolSize = max(1, checkmarkView.intrinsicContentSize.width)
        let targetDiameter = max(18, diameter - outlineLayer.lineWidth * 0.5)
        let scale = (targetDiameter / symbolSize) * 1.18 // ~1.18 compensates for SF Symbol inner padding

        checkmarkBaseTransform = CGAffineTransform(scaleX: scale, y: scale)
        checkmarkView.center = sphereLayer.position

        if copyResetWorkItem == nil {
            checkmarkView.transform = checkmarkView.alpha < 0.05
                ? checkmarkBaseTransform.scaledBy(x: 0.85, y: 0.85)
                : checkmarkBaseTransform
        }
    }

    func showCopyConfirmation() {
        copyResetWorkItem?.cancel()

        let feedbackGenerator = UINotificationFeedbackGenerator()
        feedbackGenerator.prepare()
        feedbackGenerator.notificationOccurred(.success)

        let reset = DispatchWorkItem { [weak self] in
            guard let self else { return }
            UIView.animate(
                withDuration: 0.34,
                delay: 0,
                options: [.curveEaseInOut, .beginFromCurrentState]
            ) {
                self.checkmarkView.alpha = 0
                self.checkmarkView.transform = self.checkmarkBaseTransform.scaledBy(x: 0.85, y: 0.85)
                self.sphereLayer.opacity = 1
            } completion: { _ in
                self.copyResetWorkItem = nil
                self.updateAppearance()
            }
        }
        copyResetWorkItem = reset

        UIView.animate(
            withDuration: 0.22,
            delay: 0,
            options: [.curveEaseOut, .beginFromCurrentState]
        ) {
            self.sphereLayer.opacity = 0
            self.checkmarkView.alpha = 1
            self.checkmarkView.transform = self.checkmarkBaseTransform
        }

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.95, execute: reset)
    }

    @objc private func handleTap() {
        onTap?()
    }
}

// MARK: - UIKit Zoomable Canvas

private final class ResetAnimation {
    private var displayLink: CADisplayLink?
    private let startTime: CFTimeInterval
    private let duration: CFTimeInterval
    private let fromZoom: CGFloat
    private let toZoom: CGFloat
    private let fromOffset: CGPoint
    private let onStep: (CGFloat, CGFloat, CGPoint) -> Void
    private let onComplete: () -> Void

    init(
        duration: CFTimeInterval = 0.42,
        fromZoom: CGFloat,
        toZoom: CGFloat = 1.0,
        fromOffset: CGPoint,
        onStep: @escaping (CGFloat, CGFloat, CGPoint) -> Void,
        onComplete: @escaping () -> Void
    ) {
        self.duration = duration
        self.fromZoom = fromZoom
        self.toZoom = toZoom
        self.fromOffset = fromOffset
        self.onStep = onStep
        self.onComplete = onComplete
        self.startTime = CACurrentMediaTime()

        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.add(to: .main, forMode: .common)
        self.displayLink = link
    }

    func cancel() {
        displayLink?.invalidate()
        displayLink = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        let elapsed = CACurrentMediaTime() - startTime
        let rawT = min(max(elapsed / duration, 0), 1)
        let eased = 1 - pow(1 - rawT, 3)
        let zoom = fromZoom + (toZoom - fromZoom) * eased

        onStep(eased, zoom, fromOffset)

        if rawT >= 1 {
            cancel()
            onComplete()
        }
    }
}

private struct ZoomableCanvasView: UIViewRepresentable {
    @Binding var thoughts: [Thought]
    @Binding var editingThoughtID: UUID?
    let isGroupingMode: Bool
    let isHapticsEnabled: Bool
    let canvasSize: CGSize
    let centerRequestID: Int
    let indicatorController: BubbleIndicatorController
    let onViewportChange: (CanvasViewport) -> Void
    let onCanvasTap: (CGPoint) -> Void
    let onCommitThoughtEdit: (UUID, String) -> Void
    let onToggleSeal: (Thought) -> Void
    let onDeleteThought: (Thought) -> Void
    let onDuplicateThought: (Thought) -> Void
    let onCopyThought: (Thought) -> Void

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

        let circlePanGesture = UIPanGestureRecognizer(
            target: context.coordinator,
            action: #selector(Coordinator.handleGroupCirclePan(_:))
        )
        circlePanGesture.cancelsTouchesInView = false
        circlePanGesture.delegate = context.coordinator
        container.addGestureRecognizer(circlePanGesture)

        context.coordinator.scrollView = scrollView
        context.coordinator.containerView = container
        scrollView.onLayout = { [weak coordinator = context.coordinator] sv in
            coordinator?.handleScrollViewLayout(sv)
        }
        context.coordinator.syncThoughts(thoughts, isGroupingMode: isGroupingMode)

        return scrollView
    }

    func updateUIView(_ scrollView: UIScrollView, context: Context) {
        context.coordinator.parent = self
        context.coordinator.syncThoughts(thoughts, isGroupingMode: isGroupingMode)

        if context.coordinator.lastCenterRequestID != centerRequestID {
            context.coordinator.lastCenterRequestID = centerRequestID
            context.coordinator.centerCanvas(animated: true)
        }
    }

    private final class CenteringScrollView: UIScrollView {
        var onLayout: ((UIScrollView) -> Void)?
        var suppressAutoScrollToFirstResponder = false

        override func layoutSubviews() {
            super.layoutSubviews()
            onLayout?(self)
        }

        override func scrollRectToVisible(_ rect: CGRect, animated: Bool) {
            guard !suppressAutoScrollToFirstResponder else { return }
            super.scrollRectToVisible(rect, animated: animated)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: ZoomableCanvasView
        weak var scrollView: UIScrollView?
        weak var containerView: CanvasContainerView?
        var lastCenterRequestID = 0

        private var needsInitialCenter = true
        private var userHasInteracted = false
        private var currentZoomScale: CGFloat = 1.0
        private var bubbleViews: [UUID: ThoughtBubbleView] = [:]
        private var groupCircleLayers: [UUID: CAShapeLayer] = [:]
        private var groupDragAnchorID: UUID?
        private var groupDragStartCenters: [UUID: CGPoint] = [:]
        private var groupCircleBounds: [UUID: (center: CGPoint, radius: CGFloat)] = [:]
        private var activeCircleDragGroupID: UUID?
        private var circleDragStartLocation: CGPoint = .zero
        private var circleDragStartCenters: [UUID: CGPoint] = [:]
        private var proximityLinkLayer: CAShapeLayer?
        private let proximityConnectGenerator = UIImpactFeedbackGenerator(style: .rigid)
        private let proximityDisconnectGenerator = UIImpactFeedbackGenerator(style: .soft)
        private let proximitySliderGenerator = UISelectionFeedbackGenerator()
        private var connectedProximityIDs: Set<UUID> = []
        private var lastProximityOpacityStep: Int?
        private var resetAnimation: ResetAnimation?
        private var activeEditingID: UUID?
        private var latestKeyboardFrameInScreen: CGRect?

        init(parent: ZoomableCanvasView) {
            self.parent = parent
            super.init()
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleKeyboardWillChangeFrame(_:)),
                name: UIResponder.keyboardWillChangeFrameNotification,
                object: nil
            )
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleKeyboardWillHide(_:)),
                name: UIResponder.keyboardWillHideNotification,
                object: nil
            )
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
        }

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            containerView
        }

        func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
            resetAnimation?.cancel()
            resetAnimation = nil
            userHasInteracted = true
            needsInitialCenter = false
            clearProximityLinkLine()
        }

        func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
            resetAnimation?.cancel()
            resetAnimation = nil
            userHasInteracted = true
            needsInitialCenter = false
            clearProximityLinkLine()
        }

        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            updateIndicator(scrollView)
            emitViewport(scrollView)
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            currentZoomScale = scrollView.zoomScale
            updateIndicator(scrollView)
            emitViewport(scrollView)
        }

        func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
            currentZoomScale = scale
            let rasterScale = scale * effectiveScreenScale(for: scrollView)
            for bubble in bubbleViews.values {
                bubble.updateContentScale(rasterScale, zoomScale: scale)
            }
            DispatchQueue.main.async { [weak self, weak scrollView] in
                guard let self, let scrollView else { return }
                let settledScale = scrollView.zoomScale
                let settledRasterScale = settledScale * self.effectiveScreenScale(for: scrollView)
                for bubble in self.bubbleViews.values {
                    bubble.updateContentScale(settledRasterScale, zoomScale: settledScale)
                }
                self.updateGroupOutlines(
                    isGroupingMode: self.parent.isGroupingMode,
                    rasterScale: settledRasterScale,
                    zoomScale: settledScale
                )
            }
            updateIndicator(scrollView)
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
                    self.updateIndicator(scrollView)
                    self.emitViewport(scrollView)
                }
            }

            updateIndicator(scrollView)
            emitViewport(scrollView)
            updateGroupOutlines(isGroupingMode: parent.isGroupingMode)
        }

        private func centeredOffset(for scrollView: UIScrollView) -> CGPoint {
            let offsetX = max(0, (parent.canvasSize.width - scrollView.bounds.width) / 2)
            let offsetY = max(0, (parent.canvasSize.height - scrollView.bounds.height) / 2)
            return CGPoint(x: offsetX, y: offsetY)
        }

        private func minMaxClamped(_ point: CGPoint, maxX: CGFloat, maxY: CGFloat) -> CGPoint {
            CGPoint(
                x: min(max(point.x, 0), maxX),
                y: min(max(point.y, 0), maxY)
            )
        }

        private func updateIndicator(_ scrollView: UIScrollView) {
            guard let indicatorView = parent.indicatorController.view else { return }
            indicatorView.update(
                zoomScale: scrollView.zoomScale,
                contentOffset: scrollView.contentOffset,
                viewportSize: scrollView.bounds.size,
                contentSize: scrollView.contentSize
            )
        }

        private func emitViewport(_ scrollView: UIScrollView) {
            parent.onViewportChange(
                CanvasViewport(
                    contentOffset: scrollView.contentOffset,
                    zoomScale: scrollView.zoomScale
                )
            )
        }

        @objc private func handleKeyboardWillChangeFrame(_ notification: Notification) {
            guard
                let userInfo = notification.userInfo,
                let endFrameScreen = userInfo[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
            else { return }

            latestKeyboardFrameInScreen = endFrameScreen

            guard let activeEditingID else { return }
            let duration = (userInfo[UIResponder.keyboardAnimationDurationUserInfoKey] as? NSNumber)?.doubleValue ?? 0.25
            let rawCurve = (userInfo[UIResponder.keyboardAnimationCurveUserInfoKey] as? NSNumber)?.uintValue ?? 7
            let options = UIView.AnimationOptions(rawValue: rawCurve << 16).union(.beginFromCurrentState)
            ensureBubbleAboveKeyboardIfNeeded(
                id: activeEditingID,
                duration: duration,
                options: options
            )
        }

        @objc private func handleKeyboardWillHide(_ notification: Notification) {
            latestKeyboardFrameInScreen = nil
        }

        func setActiveEditingBubble(_ id: UUID?) {
            activeEditingID = id
            (scrollView as? CenteringScrollView)?.suppressAutoScrollToFirstResponder = (id != nil)
            parent.editingThoughtID = id

            if let id {
                ensureBubbleAboveKeyboardIfNeeded(
                    id: id,
                    duration: 0.25,
                    options: [.curveEaseOut, .beginFromCurrentState]
                )
            }
        }

        func handleBoundsChangedWhileEditing(id: UUID) {
            guard activeEditingID == id else { return }
            ensureBubbleAboveKeyboardIfNeeded(
                id: id,
                duration: 0.15,
                options: [.curveEaseOut, .beginFromCurrentState]
            )
        }

        private func ensureBubbleAboveKeyboardIfNeeded(
            id: UUID,
            duration: TimeInterval,
            options: UIView.AnimationOptions
        ) {
            guard
                let scrollView,
                let window = scrollView.window,
                let keyboardFrame = latestKeyboardFrameInScreen
            else { return }

            let keyboardFrameInWindow = window.convert(keyboardFrame, from: nil)
            let keyboardTop = scrollView.convert(keyboardFrameInWindow, from: window).minY
            ensureBubbleAbove(
                keyboardTop: keyboardTop,
                id: id,
                duration: duration,
                options: options
            )
        }

        private func ensureBubbleAbove(
            keyboardTop: CGFloat,
            id: UUID,
            duration: TimeInterval,
            options: UIView.AnimationOptions
        ) {
            guard let scrollView, let bubble = bubbleViews[id] else { return }

            let bubbleFrame = bubble.convert(bubble.bounds, to: scrollView)
            let visibleBottom = keyboardTop - 20
            guard bubbleFrame.maxY > visibleBottom else { return }

            let deltaY = bubbleFrame.maxY - visibleBottom
            let maxOffsetY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
            let targetY = min(maxOffsetY, scrollView.contentOffset.y + deltaY)
            guard abs(targetY - scrollView.contentOffset.y) > 0.5 else { return }

            UIView.animate(withDuration: duration, delay: 0, options: options) {
                scrollView.contentOffset.y = targetY
            } completion: { _ in
                self.updateIndicator(scrollView)
                self.emitViewport(scrollView)
            }
        }

        func centerCanvas(animated: Bool) {
            guard let scrollView else { return }
            needsInitialCenter = false
            resetAnimation?.cancel()
            resetAnimation = nil

            let startZoom = scrollView.zoomScale
            let startOffset = scrollView.contentOffset
            let targetOffset = centeredOffset(for: scrollView)
            let startCenterInCanvas = CGPoint(
                x: (startOffset.x + scrollView.bounds.width * 0.5) / max(0.01, startZoom),
                y: (startOffset.y + scrollView.bounds.height * 0.5) / max(0.01, startZoom)
            )
            let canvasCenter = CGPoint(x: parent.canvasSize.width * 0.5, y: parent.canvasSize.height * 0.5)

            let applyScaleAndFinish = {
                let rasterScale = self.effectiveScreenScale(for: scrollView)
                self.currentZoomScale = 1.0
                for bubble in self.bubbleViews.values {
                    bubble.updateContentScale(rasterScale, zoomScale: 1.0)
                }
                self.updateGroupOutlines(
                    isGroupingMode: self.parent.isGroupingMode,
                    rasterScale: rasterScale,
                    zoomScale: 1.0
                )
                self.updateIndicator(scrollView)
                self.emitViewport(scrollView)
            }

            guard animated else {
                scrollView.zoomScale = 1.0
                scrollView.contentOffset = targetOffset
                applyScaleAndFinish()
                return
            }

            resetAnimation = ResetAnimation(
                duration: 0.42,
                fromZoom: startZoom,
                toZoom: 1.0,
                fromOffset: startOffset,
                onStep: { [weak self, weak scrollView] eased, zoom, fromOffset in
                    guard let self, let scrollView else { return }

                    if abs(scrollView.zoomScale - zoom) > 0.0005 {
                        scrollView.zoomScale = zoom
                    }

                    let targetOffset = self.centeredOffset(for: scrollView)
                    let interpCenter = CGPoint(
                        x: startCenterInCanvas.x + (canvasCenter.x - startCenterInCanvas.x) * eased,
                        y: startCenterInCanvas.y + (canvasCenter.y - startCenterInCanvas.y) * eased
                    )
                    let desiredOffset = CGPoint(
                        x: interpCenter.x * zoom - scrollView.bounds.width * 0.5,
                        y: interpCenter.y * zoom - scrollView.bounds.height * 0.5
                    )
                    let maxX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
                    let maxY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
                    let clampedDesired = self.minMaxClamped(desiredOffset, maxX: maxX, maxY: maxY)

                    let directOffset = CGPoint(
                        x: fromOffset.x + (targetOffset.x - fromOffset.x) * eased,
                        y: fromOffset.y + (targetOffset.y - fromOffset.y) * eased
                    )
                    let blendedOffset = CGPoint(
                        x: clampedDesired.x + (targetOffset.x - clampedDesired.x) * (eased * eased),
                        y: clampedDesired.y + (targetOffset.y - clampedDesired.y) * (eased * eased)
                    )

                    let isZooming = abs(1.0 - startZoom) > 0.001
                    scrollView.contentOffset = eased > 0.995
                        ? targetOffset
                        : self.minMaxClamped(isZooming ? blendedOffset : directOffset, maxX: maxX, maxY: maxY)

                    self.updateIndicator(scrollView)
                    self.emitViewport(scrollView)
                },
                onComplete: { [weak self, weak scrollView] in
                    guard let self, let scrollView else { return }
                    self.resetAnimation = nil
                    scrollView.zoomScale = 1.0
                    scrollView.contentOffset = self.centeredOffset(for: scrollView)
                    applyScaleAndFinish()
                }
            )
        }

        func zoomToBubbleAndEdit(id: UUID, completion: @escaping () -> Void) {
            guard
                let scrollView,
                let bubble = bubbleViews[id]
            else {
                completion()
                return
            }

            guard scrollView.zoomScale < 1.0 else {
                completion()
                return
            }

            resetAnimation?.cancel()
            resetAnimation = nil
            needsInitialCenter = false
            userHasInteracted = true

            let bubbleCenterInCanvas = bubble.center
            let targetZoom: CGFloat = 1.0
            let maxOffsetX = max(0, parent.canvasSize.width - scrollView.bounds.width)
            let maxOffsetY = max(0, parent.canvasSize.height - scrollView.bounds.height)

            let rawOffsetX = bubbleCenterInCanvas.x * targetZoom - scrollView.bounds.width * 0.5
            let rawOffsetY = bubbleCenterInCanvas.y * targetZoom - scrollView.bounds.height * 0.5
            let targetOffset = CGPoint(
                x: min(max(rawOffsetX, 0), maxOffsetX),
                y: min(max(rawOffsetY, 0), maxOffsetY)
            )

            let wasSuppressingAutoScroll = (scrollView as? CenteringScrollView)?.suppressAutoScrollToFirstResponder ?? false
            (scrollView as? CenteringScrollView)?.suppressAutoScrollToFirstResponder = true

            UIView.animate(
                withDuration: 0.28,
                delay: 0,
                options: [.curveEaseOut, .beginFromCurrentState]
            ) {
                scrollView.zoomScale = targetZoom
                scrollView.contentOffset = targetOffset
                self.updateIndicator(scrollView)
            } completion: { [weak self] _ in
                guard let self else {
                    completion()
                    return
                }
                self.currentZoomScale = 1.0
                let rasterScale = self.effectiveScreenScale(for: scrollView)
                for view in self.bubbleViews.values {
                    view.updateContentScale(rasterScale, zoomScale: 1.0)
                }
                self.emitViewport(scrollView)
                (scrollView as? CenteringScrollView)?.suppressAutoScrollToFirstResponder = wasSuppressingAutoScroll
                completion()
            }
        }

        private func bubbleSize(for id: UUID) -> CGSize {
            if let bounds = bubbleViews[id]?.bounds, bounds.width > 0, bounds.height > 0 {
                return bounds.size
            }
            if let text = parent.thoughts.first(where: { $0.id == id })?.text {
                return estimatedBubbleSize(for: text)
            }
            return CGSize(width: 120, height: 44)
        }

        private func edgeDistance(from idA: UUID, centerA: CGPoint, to idB: UUID, centerB: CGPoint) -> CGFloat {
            bubbleEdgeDistance(
                centerA: centerA,
                sizeA: bubbleSize(for: idA),
                centerB: centerB,
                sizeB: bubbleSize(for: idB)
            )
        }

        private func updateProximityLinkLine(forDraggedID draggedID: UUID, center: CGPoint) {
            guard !parent.isGroupingMode, let containerView else {
                clearProximityLinkLine()
                return
            }

            // Hysteresis band: connect at <= threshold, stay attached until > threshold + 8.
            let hysteresisBand: CGFloat = 8
            let candidates = parent.thoughts.compactMap { target -> (thought: Thought, gap: CGFloat)? in
                guard target.id != draggedID else { return nil }
                let gap = edgeDistance(from: draggedID, centerA: center, to: target.id, centerB: target.position)
                return gap <= groupEdgeDistanceThreshold + hysteresisBand ? (target, gap) : nil
            }

            let activeTargets = candidates.filter { pair in
                pair.gap <= groupEdgeDistanceThreshold || connectedProximityIDs.contains(pair.thought.id)
            }

            guard !activeTargets.isEmpty else {
                if parent.isHapticsEnabled && !connectedProximityIDs.isEmpty {
                    let intensity = min(0.85, 0.55 + 0.15 * CGFloat(connectedProximityIDs.count - 1))
                    proximityDisconnectGenerator.impactOccurred(intensity: intensity)
                }
                clearProximityLinkLine()
                return
            }

            let currentIDs = Set(activeTargets.map(\.thought.id))
            let newlyConnected = currentIDs.subtracting(connectedProximityIDs)
            let newlyDisconnected = connectedProximityIDs.subtracting(currentIDs)

            if parent.isHapticsEnabled && !newlyConnected.isEmpty {
                let intensity = min(1.0, 0.75 + 0.15 * CGFloat(newlyConnected.count - 1))
                proximityConnectGenerator.impactOccurred(intensity: intensity)
                proximityConnectGenerator.prepare()
                proximitySliderGenerator.prepare()
            }

            if parent.isHapticsEnabled && !newlyDisconnected.isEmpty {
                let intensity = min(0.85, 0.55 + 0.15 * CGFloat(newlyDisconnected.count - 1))
                proximityDisconnectGenerator.impactOccurred(intensity: intensity)
                proximityDisconnectGenerator.prepare()
            }

            connectedProximityIDs = currentIDs

            let activeZoom = scrollView?.zoomScale ?? currentZoomScale
            let screenScale = scrollView.map(effectiveScreenScale(for:)) ?? 1.0
            let rasterScale = max(1.0, activeZoom * screenScale)

            let layer: CAShapeLayer
            if let existing = proximityLinkLayer {
                layer = existing
            } else {
                let created = CAShapeLayer()
                created.fillColor = UIColor.clear.cgColor
                created.lineCap = .round
                created.lineDashPattern = [6, 6]
                containerView.layer.insertSublayer(created, at: 0)
                proximityLinkLayer = created
                layer = created
            }

            let path = UIBezierPath()
            var strongestProximity: CGFloat = 0

            for (target, gap) in activeTargets {
                path.move(to: center)
                path.addLine(to: target.position)

                let proximityStrength = max(0, 1.0 - (gap / max(1, groupEdgeDistanceThreshold)))
                strongestProximity = max(strongestProximity, proximityStrength)
            }

            let labelColor = UIColor.label.resolvedColor(with: containerView.traitCollection)
            let opacity = 0.18 + 0.32 * strongestProximity
            let step = Int((strongestProximity * 10.0).rounded())

            if newlyConnected.isEmpty && newlyDisconnected.isEmpty {
                if let previousStep = lastProximityOpacityStep, previousStep != step {
                    if parent.isHapticsEnabled {
                        proximitySliderGenerator.selectionChanged()
                        proximitySliderGenerator.prepare()
                    }
                }
            }
            lastProximityOpacityStep = step

            CATransaction.begin()
            CATransaction.setDisableActions(true)
            layer.contentsScale = rasterScale
            layer.strokeColor = labelColor.withAlphaComponent(opacity).cgColor
            layer.lineWidth = max(1.2, 2.0 / max(0.35, min(activeZoom, 2.0)))
            layer.path = path.cgPath
            CATransaction.commit()
        }

        private func clearProximityLinkLine() {
            proximityLinkLayer?.removeFromSuperlayer()
            proximityLinkLayer = nil
            connectedProximityIDs.removeAll()
            lastProximityOpacityStep = nil
        }

        private func handleBubbleDragBegan(id: UUID) {
            groupDragAnchorID = id
            groupDragStartCenters.removeAll()

            if !parent.isGroupingMode && parent.isHapticsEnabled {
                proximityConnectGenerator.prepare()
                proximityDisconnectGenerator.prepare()
                proximitySliderGenerator.prepare()
            }

            guard parent.isGroupingMode,
                  let dragged = parent.thoughts.first(where: { $0.id == id }),
                  let gid = dragged.groupID else { return }

            let memberIDs = Set(parent.thoughts.filter { $0.groupID == gid }.map(\.id))
            guard memberIDs.count >= 2 else { return }

            for thought in parent.thoughts where memberIDs.contains(thought.id) {
                groupDragStartCenters[thought.id] = thought.position
            }
        }

        func handleBubbleDragging(id: UUID, newCenter: CGPoint, isFinal: Bool) {
            guard let idx = parent.thoughts.firstIndex(where: { $0.id == id }) else { return }
            let oldCenter = parent.thoughts[idx].position
            parent.thoughts[idx].position = newCenter

            guard parent.isGroupingMode else {
                if isFinal {
                    groupDragAnchorID = nil
                    groupDragStartCenters.removeAll()
                    clearProximityLinkLine()
                    updateGroupOutlines(isGroupingMode: parent.isGroupingMode)
                } else {
                    updateProximityLinkLine(forDraggedID: id, center: newCenter)
                }
                return
            }

            clearProximityLinkLine()

            // Move co-members together when dragging a grouped bubble from its snapshot.
            if groupDragAnchorID == id,
               let anchorStart = groupDragStartCenters[id],
               let gid = parent.thoughts[idx].groupID {
                let deltaX = newCenter.x - anchorStart.x
                let deltaY = newCenter.y - anchorStart.y

                for i in parent.thoughts.indices where i != idx && parent.thoughts[i].groupID == gid {
                    if let start = groupDragStartCenters[parent.thoughts[i].id] {
                        let memberPos = CGPoint(x: start.x + deltaX, y: start.y + deltaY)
                        parent.thoughts[i].position = memberPos
                        bubbleViews[parent.thoughts[i].id]?.center = memberPos
                    }
                }
            } else if let gid = parent.thoughts[idx].groupID {
                // Fallback if a bubble just joined a group mid-drag.
                let deltaX = newCenter.x - oldCenter.x
                let deltaY = newCenter.y - oldCenter.y
                for i in parent.thoughts.indices where i != idx && parent.thoughts[i].groupID == gid {
                    let memberPos = CGPoint(
                        x: parent.thoughts[i].position.x + deltaX,
                        y: parent.thoughts[i].position.y + deltaY
                    )
                    parent.thoughts[i].position = memberPos
                    bubbleViews[parent.thoughts[i].id]?.center = memberPos
                }
            }

            // Evaluate proximity to other bubbles in grouping mode.
            let candidates = parent.thoughts.enumerated().filter { $0.offset != idx }
            let nearestWithGap = candidates.min { a, b in
                edgeDistance(from: id, centerA: newCenter, to: a.element.id, centerB: a.element.position) <
                edgeDistance(from: id, centerA: newCenter, to: b.element.id, centerB: b.element.position)
            }

            if let nearest = nearestWithGap,
               edgeDistance(from: id, centerA: newCenter, to: nearest.element.id, centerB: nearest.element.position) <= groupEdgeDistanceThreshold {
                let targetGroupID = nearest.element.groupID ?? parent.thoughts[idx].groupID ?? UUID()
                let oldDraggedGroupID = parent.thoughts[idx].groupID
                let oldNearestGroupID = parent.thoughts[nearest.offset].groupID

                for i in parent.thoughts.indices {
                    let gid = parent.thoughts[i].groupID
                    if i == idx || i == nearest.offset
                        || (gid != nil && (gid == oldDraggedGroupID || gid == oldNearestGroupID)) {
                        parent.thoughts[i].groupID = targetGroupID
                    }
                }
            } else {
                parent.thoughts[idx].groupID = nil
            }

            // Dissolve any group with fewer than 2 members.
            let counts = Dictionary(grouping: parent.thoughts.compactMap(\.groupID), by: { $0 }).mapValues(\.count)
            for i in parent.thoughts.indices {
                if let gid = parent.thoughts[i].groupID, (counts[gid] ?? 0) < 2 {
                    parent.thoughts[i].groupID = nil
                }
            }

            // Sync bubble groupIDs and redraw circular outlines smoothly.
            for thought in parent.thoughts {
                bubbleViews[thought.id]?.setGroupID(thought.groupID)
            }
            updateGroupOutlines(isGroupingMode: parent.isGroupingMode)

            if isFinal {
                groupDragAnchorID = nil
                groupDragStartCenters.removeAll()
            }
        }

        private func updateGroupOutlines(
            isGroupingMode: Bool,
            rasterScale: CGFloat? = nil,
            zoomScale: CGFloat? = nil,
            animate: Bool = true
        ) {
            guard let containerView else { return }

            guard isGroupingMode else {
                for (_, layer) in groupCircleLayers {
                    layer.removeFromSuperlayer()
                }
                groupCircleLayers.removeAll()
                groupCircleBounds.removeAll()
                clearCircleDragState()
                return
            }

            let activeZoom = zoomScale ?? (scrollView?.zoomScale ?? currentZoomScale)
            let activeRaster = rasterScale ?? (activeZoom * (scrollView.map(effectiveScreenScale(for:)) ?? 1.0))

            let grouped = Dictionary(grouping: parent.thoughts.filter { $0.groupID != nil }, by: { $0.groupID! })
            let validGroupIDs = Set(grouped.filter { $0.value.count >= 2 }.keys)

            for (gid, layer) in groupCircleLayers where !validGroupIDs.contains(gid) {
                layer.removeFromSuperlayer()
                groupCircleLayers.removeValue(forKey: gid)
                groupCircleBounds.removeValue(forKey: gid)
            }

            let strokeColor = UIColor.label.resolvedColor(with: containerView.traitCollection).withAlphaComponent(0.32).cgColor
            let fillColor = UIColor.secondarySystemBackground.resolvedColor(with: containerView.traitCollection).withAlphaComponent(0.22).cgColor
            let lineWidth = max(1.2, 2.0 / max(0.35, min(activeZoom, 2.0)))

            for gid in validGroupIDs {
                let members = (grouped[gid] ?? []).filter { bubbleViews[$0.id] != nil }
                guard members.count >= 2 else { continue }

                var minX = CGFloat.greatestFiniteMagnitude
                var minY = CGFloat.greatestFiniteMagnitude
                var maxX = -CGFloat.greatestFiniteMagnitude
                var maxY = -CGFloat.greatestFiniteMagnitude

                for member in members {
                    let bubble = bubbleViews[member.id]
                    let halfW = (bubble?.bounds.width ?? 120) * 0.5
                    let halfH = (bubble?.bounds.height ?? 50) * 0.5
                    minX = min(minX, member.position.x - halfW)
                    minY = min(minY, member.position.y - halfH)
                    maxX = max(maxX, member.position.x + halfW)
                    maxY = max(maxY, member.position.y + halfH)
                }

                let center = CGPoint(x: (minX + maxX) * 0.5, y: (minY + maxY) * 0.5)
                var maxDist: CGFloat = 0
                for member in members {
                    let bubble = bubbleViews[member.id]
                    let halfW = (bubble?.bounds.width ?? 120) * 0.5
                    let halfH = (bubble?.bounds.height ?? 50) * 0.5
                    let cornerDist = hypot(abs(member.position.x - center.x) + halfW, abs(member.position.y - center.y) + halfH)
                    maxDist = max(maxDist, cornerDist)
                }

                let radius = maxDist + groupCirclePadding
                let circleRect = CGRect(
                    x: center.x - radius,
                    y: center.y - radius,
                    width: radius * 2,
                    height: radius * 2
                )
                groupCircleBounds[gid] = (center: center, radius: radius)

                let layer: CAShapeLayer
                if let existing = groupCircleLayers[gid] {
                    layer = existing
                } else {
                    layer = CAShapeLayer()
                    layer.lineJoin = .round
                    containerView.layer.insertSublayer(layer, at: 0)
                    groupCircleLayers[gid] = layer
                }

                let newPath = UIBezierPath(ovalIn: circleRect).cgPath
                let oldPath = layer.path

                layer.contentsScale = max(1.0, activeRaster)
                layer.strokeColor = strokeColor
                layer.fillColor = fillColor
                layer.lineWidth = lineWidth
                layer.path = newPath

                if animate, activeCircleDragGroupID == nil, groupDragAnchorID == nil, let oldPath {
                    let anim = CABasicAnimation(keyPath: "path")
                    anim.fromValue = oldPath
                    anim.toValue = newPath
                    anim.duration = 0.16
                    anim.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    layer.add(anim, forKey: "groupCircleMorph")
                }
            }
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldReceive touch: UITouch
        ) -> Bool {
            guard parent.isGroupingMode, let containerView else { return false }

            let location = touch.location(in: containerView)
            var hitView = containerView.hitTest(location, with: nil)
            while let view = hitView {
                if view is ThoughtBubbleView {
                    return false
                }
                hitView = view.superview
            }

            return groupIDContainingCircle(at: location) != nil
        }

        private func groupIDContainingCircle(at point: CGPoint) -> UUID? {
            // Check topmost/most recently added circles first.
            for (gid, circle) in groupCircleBounds.reversed() {
                let distance = hypot(point.x - circle.center.x, point.y - circle.center.y)
                if distance <= circle.radius {
                    return gid
                }
            }
            return nil
        }

        @objc func handleGroupCirclePan(_ gesture: UIPanGestureRecognizer) {
            guard parent.isGroupingMode, let containerView else {
                clearCircleDragState()
                return
            }

            let location = gesture.location(in: containerView)

            switch gesture.state {
            case .began:
                guard let gid = groupIDContainingCircle(at: location) else { return }
                let memberCenters = Dictionary(
                    uniqueKeysWithValues: parent.thoughts
                        .filter { $0.groupID == gid }
                        .map { ($0.id, $0.position) }
                )
                guard memberCenters.count >= 2 else { return }

                resetAnimation?.cancel()
                resetAnimation = nil
                userHasInteracted = true
                needsInitialCenter = false

                activeCircleDragGroupID = gid
                circleDragStartLocation = location
                circleDragStartCenters = memberCenters

            case .changed:
                guard let gid = activeCircleDragGroupID else { return }
                let deltaX = location.x - circleDragStartLocation.x
                let deltaY = location.y - circleDragStartLocation.y

                for i in parent.thoughts.indices where parent.thoughts[i].groupID == gid {
                    let id = parent.thoughts[i].id
                    guard let startCenter = circleDragStartCenters[id] else { continue }
                    let nextCenter = CGPoint(x: startCenter.x + deltaX, y: startCenter.y + deltaY)
                    parent.thoughts[i].position = nextCenter
                    bubbleViews[id]?.center = nextCenter
                }

                updateGroupOutlines(isGroupingMode: true, animate: false)

            case .ended, .cancelled, .failed:
                if activeCircleDragGroupID != nil {
                    updateGroupOutlines(isGroupingMode: true, animate: false)
                }
                clearCircleDragState()

            default:
                break
            }
        }

        private func clearCircleDragState() {
            activeCircleDragGroupID = nil
            circleDragStartLocation = .zero
            circleDragStartCenters.removeAll()
        }

        @objc func handleCanvasTap(_ gesture: UITapGestureRecognizer) {
            guard let containerView else { return }
            let location = gesture.location(in: containerView)
            var hitView = containerView.hitTest(location, with: nil)
            while let view = hitView {
                if view is ThoughtBubbleView { return }
                hitView = view.superview
            }
            parent.onCanvasTap(location)
        }

        func syncThoughts(_ thoughts: [Thought], isGroupingMode: Bool) {
            guard let containerView else { return }
            let activeIDs = Set(thoughts.map(\.id))

            for (id, view) in bubbleViews where !activeIDs.contains(id) {
                if activeEditingID == id {
                    setActiveEditingBubble(nil)
                }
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
                    bubble.onBeginEditing = { [weak self] id in
                        self?.setActiveEditingBubble(id)
                    }
                    bubble.onCancelEditing = { [weak self] id in
                        guard let self, self.activeEditingID == id else { return }
                        self.setActiveEditingBubble(nil)
                    }
                    bubble.onCommitText = { [weak self] id, text in
                        guard let self else { return }
                        self.parent.onCommitThoughtEdit(id, text)
                        if self.activeEditingID == id {
                            self.setActiveEditingBubble(nil)
                        }
                    }
                    bubble.onBoundsChangedWhileEditing = { [weak self] id in
                        self?.handleBoundsChangedWhileEditing(id: id)
                    }
                    bubble.onTap = { [weak self] id in
                        guard let self, let current = self.parent.thoughts.first(where: { $0.id == id }) else { return }
                        guard !current.isSealed else { return }

                        let currentZoom = self.scrollView?.zoomScale ?? self.currentZoomScale
                        if currentZoom < 1.0 {
                            self.zoomToBubbleAndEdit(id: id) {
                                self.bubbleViews[id]?.beginEditing()
                            }
                        } else {
                            self.bubbleViews[id]?.beginEditing()
                        }
                    }
                    bubble.onToggleSeal = { [weak self] id in
                        guard let self, let current = self.parent.thoughts.first(where: { $0.id == id }) else { return }
                        self.parent.onToggleSeal(current)
                    }
                    bubble.onDelete = { [weak self] id in
                        guard let self, let current = self.parent.thoughts.first(where: { $0.id == id }) else { return }
                        self.parent.onDeleteThought(current)
                    }
                    bubble.onDuplicate = { [weak self] id in
                        guard let self, let current = self.parent.thoughts.first(where: { $0.id == id }) else { return }
                        self.parent.onDuplicateThought(current)
                    }
                    bubble.onCopy = { [weak self] id in
                        guard let self, let current = self.parent.thoughts.first(where: { $0.id == id }) else { return }
                        self.parent.onCopyThought(current)
                    }
                    bubble.onPositionBegan = { [weak self] id in
                        self?.handleBubbleDragBegan(id: id)
                    }
                    bubble.onPositionDragging = { [weak self] id, newCenter in
                        self?.handleBubbleDragging(id: id, newCenter: newCenter, isFinal: false)
                    }
                    bubble.onPositionChanged = { [weak self] id, newCenter in
                        self?.handleBubbleDragging(id: id, newCenter: newCenter, isFinal: true)
                    }
                    containerView.addSubview(bubble)
                    bubbleViews[thought.id] = bubble
                }

                bubble.configure(with: thought)
                bubble.updateContentScale(rasterScale, zoomScale: activeZoomScale)
            }

            updateGroupOutlines(
                isGroupingMode: isGroupingMode,
                rasterScale: rasterScale,
                zoomScale: activeZoomScale
            )
            if isGroupingMode {
                clearProximityLinkLine()
            }
        }
    }
}

private final class CanvasContainerView: UIView {}

// MARK: - Bubble View with Seal Trace, Context Menu & Drag

private final class ThoughtBubbleView: UIView, UIContextMenuInteractionDelegate, UIGestureRecognizerDelegate, UITextViewDelegate {
    var onBeginEditing: ((UUID) -> Void)?
    var onCancelEditing: ((UUID) -> Void)?
    var onCommitText: ((UUID, String) -> Void)?
    var onBoundsChangedWhileEditing: ((UUID) -> Void)?
    var onTap: ((UUID) -> Void)?
    var onToggleSeal: ((UUID) -> Void)?
    var onDelete: ((UUID) -> Void)?
    var onDuplicate: ((UUID) -> Void)?
    var onCopy: ((UUID) -> Void)?
    var onPositionChanged: ((UUID, CGPoint) -> Void)?
    var onPositionDragging: ((UUID, CGPoint) -> Void)?
    var onPositionBegan: ((UUID) -> Void)?

    private var thoughtID: UUID?
    private var isSealed = false
    private var groupID: UUID?
    private var isEditingInPlace = false
    private var didCommitActionInMenu = false
    private var isMenuPresented = false
    private var isTracingSealOnHold = false
    private var currentZoomScale: CGFloat = 1.0
    private var lastAppliedContentScale: CGFloat = 1.0

    private let label = UILabel()
    private let textView: UITextView = {
        if #available(iOS 16.0, *) {
            return UITextView(usingTextLayoutManager: false)
        }
        return UITextView()
    }()
    private let sealBorderLayer = CAShapeLayer()
    private var dragStartCenter: CGPoint = .zero
    private var tapGestureRecognizer: UITapGestureRecognizer?
    private var panGestureRecognizer: UIPanGestureRecognizer?
    private var contextMenuInteraction: UIContextMenuInteraction?
    private var isContextMenuInteractionAttached = false

    private var traceDisplayLink: CADisplayLink?
    private var traceStartTime: CFTimeInterval = 0
    private var traceDuration: CFTimeInterval = 0.7
    private var traceFrom: CGFloat = 0
    private var traceTo: CGFloat = 0
    private var traceCurrent: CGFloat = 0

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .secondarySystemBackground
        layer.cornerRadius = 16
        layer.cornerCurve = .continuous

        sealBorderLayer.fillColor = UIColor.clear.cgColor
        sealBorderLayer.lineCap = .round
        sealBorderLayer.lineJoin = .round
        sealBorderLayer.strokeEnd = 0
        layer.addSublayer(sealBorderLayer)

        label.numberOfLines = 0
        label.font = .preferredFont(forTextStyle: .body)
        label.textColor = .label
        label.lineBreakMode = .byWordWrapping
        addSubview(label)

        textView.backgroundColor = .clear
        textView.font = .preferredFont(forTextStyle: .body)
        textView.adjustsFontForContentSizeCategory = true
        textView.textColor = .label
        textView.textContainerInset = .zero
        textView.textContainer.lineFragmentPadding = 0
        textView.textContainer.lineBreakMode = .byWordWrapping
        textView.isScrollEnabled = false
        textView.returnKeyType = .done
        textView.isHidden = true
        textView.delegate = self
        addSubview(textView)

        applyColors()

        if #available(iOS 17.0, *) {
            registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (self: Self, _) in
                self.applyColors()
            }
        }

        let interaction = UIContextMenuInteraction(delegate: self)
        contextMenuInteraction = interaction
        addInteraction(interaction)
        isContextMenuInteractionAttached = true

        let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap))
        tapGestureRecognizer = tap
        addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
        pan.delegate = self
        panGestureRecognizer = pan
        addGestureRecognizer(pan)
    }

    deinit {
        textView.delegate = nil
        stopTraceLink()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    @available(iOS, introduced: 13.0, deprecated: 17.0, message: "Use registerForTraitChanges on iOS 17+")
    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        if traitCollection.hasDifferentColorAppearance(comparedTo: previousTraitCollection) {
            applyColors()
        }
    }

    private func applyColors() {
        let labelColor = UIColor.label.resolvedColor(with: traitCollection)
        sealBorderLayer.strokeColor = labelColor.cgColor
    }

    func setGroupID(_ id: UUID?) {
        groupID = id
    }

    func configure(with thought: Thought) {
        thoughtID = thought.id
        groupID = thought.groupID
        let previousSealed = isSealed
        isSealed = thought.isSealed
        if isSealed && isEditingInPlace {
            textView.resignFirstResponder()
        }

        if isEditingInPlace {
            label.isHidden = true
            textView.isHidden = false
        } else {
            label.text = thought.text
            label.isHidden = false
            textView.isHidden = true
            textView.text = ""
        }

        recalculateLayout()
        center = thought.position

        if previousSealed != isSealed {
            let targetStrokeEnd: CGFloat = isSealed ? 1.0 : 0.0
            let hasMatchingTrace = traceDisplayLink != nil && abs(traceTo - targetStrokeEnd) < 0.01
            if !hasMatchingTrace {
                stopTraceLink()
                setStrokeEndImmediate(targetStrokeEnd)
            }
        } else if traceDisplayLink == nil && !isMenuPresented {
            setStrokeEndImmediate(isSealed ? 1.0 : 0.0)
        }
    }

    func beginEditing() {
        guard !isSealed, !isEditingInPlace, let thoughtID else { return }
        isEditingInPlace = true
        isTracingSealOnHold = false
        stopTraceLink()
        setStrokeEndImmediate(0.0)
        textView.text = label.text
        label.isHidden = true
        textView.isHidden = false
        updateContentScale(lastAppliedContentScale)
        tapGestureRecognizer?.isEnabled = false
        panGestureRecognizer?.isEnabled = false
        detachContextMenuInteraction()
        recalculateLayout()
        superview?.bringSubviewToFront(self)

        let end = textView.endOfDocument
        if let range = textView.textRange(from: end, to: end) {
            textView.selectedTextRange = range
        }
        onBeginEditing?(thoughtID)
        guard textView.becomeFirstResponder() else {
            isEditingInPlace = false
            label.isHidden = false
            textView.isHidden = true
            textView.text = ""
            tapGestureRecognizer?.isEnabled = true
            panGestureRecognizer?.isEnabled = true
            attachContextMenuInteraction()
            recalculateLayout()
            onCancelEditing?(thoughtID)
            return
        }
    }

    private func detachContextMenuInteraction() {
        guard isContextMenuInteractionAttached, let contextMenuInteraction else { return }
        removeInteraction(contextMenuInteraction)
        isContextMenuInteractionAttached = false
    }

    private func attachContextMenuInteraction() {
        guard !isContextMenuInteractionAttached, let contextMenuInteraction else { return }
        addInteraction(contextMenuInteraction)
        isContextMenuInteractionAttached = true
    }

    private func recalculateLayout() {
        let horizontalPadding: CGFloat = 32
        let verticalPadding: CGFloat = 20
        let maxBubbleWidth: CGFloat = 300
        let maxTextWidth = maxBubbleWidth - horizontalPadding

        let measuredSize: CGSize
        if isEditingInPlace {
            let fitting = measureEditingText(textView.text, maxWidth: maxTextWidth)
            measuredSize = CGSize(width: max(80, fitting.width), height: max(22, fitting.height))
        } else {
            measuredSize = label.sizeThatFits(CGSize(width: maxTextWidth, height: .greatestFiniteMagnitude))
        }

        let width = max(64, ceil(measuredSize.width + horizontalPadding))
        let height = max(40, ceil(measuredSize.height + verticalPadding))
        let preservedCenter = center

        bounds = CGRect(origin: .zero, size: CGSize(width: width, height: height))
        let contentFrame = CGRect(
            x: 16,
            y: 10,
            width: width - horizontalPadding,
            height: height - verticalPadding
        )
        label.frame = contentFrame
        textView.transform = .identity
        textView.layer.anchorPoint = CGPoint(x: 0.5, y: 0.5)
        textView.frame = contentFrame
        center = preservedCenter
        updateSealLineWidth()
    }

    private func measureEditingText(_ text: String, maxWidth: CGFloat) -> CGSize {
        let font = preferredBodyFont
        let measured = (text as NSString).boundingRect(
            with: CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            options: [.usesLineFragmentOrigin, .usesFontLeading],
            attributes: [.font: font],
            context: nil
        )
        return CGSize(
            width: min(maxWidth, ceil(measured.width)),
            height: ceil(measured.height)
        )
    }

    func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
        if text == "\n" {
            textView.resignFirstResponder()
            return false
        }
        return true
    }

    func textViewDidChange(_ textView: UITextView) {
        guard isEditingInPlace else { return }
        recalculateLayout()
        if let thoughtID {
            onBoundsChangedWhileEditing?(thoughtID)
        }
    }

    func textViewDidEndEditing(_ textView: UITextView) {
        guard isEditingInPlace else { return }
        isEditingInPlace = false

        let trimmed = textView.text.trimmingCharacters(in: .whitespacesAndNewlines)
        label.text = trimmed
        label.isHidden = false
        textView.isHidden = true
        tapGestureRecognizer?.isEnabled = true
        panGestureRecognizer?.isEnabled = true
        attachContextMenuInteraction()
        recalculateLayout()

        if let thoughtID {
            onCommitText?(thoughtID, trimmed)
        }
    }

    func updateContentScale(_ scale: CGFloat, zoomScale: CGFloat? = nil) {
        let clampedScale = max(1.0, scale)
        lastAppliedContentScale = clampedScale
        if let zoomScale {
            currentZoomScale = max(0.01, zoomScale)
        }

        CATransaction.begin()
        CATransaction.setDisableActions(true)
        contentScaleFactor = clampedScale
        layer.contentsScale = clampedScale
        label.contentScaleFactor = clampedScale
        label.layer.contentsScale = clampedScale
        sealBorderLayer.contentsScale = clampedScale
        applyScaleRecursive(to: textView, scale: clampedScale)
        for subview in subviews where subview !== label && subview !== textView {
            applyScaleRecursive(to: subview, scale: clampedScale)
        }
        CATransaction.commit()

        updateSealLineWidth()

        if isEditingInPlace {
            let fullRange = NSRange(location: 0, length: (textView.text as NSString).length)
            textView.layoutManager.invalidateDisplay(forCharacterRange: fullRange)
            textView.setNeedsDisplay()
        }
        setNeedsDisplay()
    }

    private var preferredBodyFont: UIFont {
        UIFont.preferredFont(forTextStyle: .body)
    }

    private func applyScaleRecursive(to view: UIView, scale: CGFloat) {
        view.contentScaleFactor = scale
        view.layer.contentsScale = scale
        applyLayerScaleRecursive(to: view.layer, scale: scale)
        for subview in view.subviews {
            applyScaleRecursive(to: subview, scale: scale)
        }
    }

    private func applyLayerScaleRecursive(to layer: CALayer, scale: CGFloat) {
        layer.contentsScale = scale
        for sublayer in layer.sublayers ?? [] {
            applyLayerScaleRecursive(to: sublayer, scale: scale)
        }
    }

    private func updateSealLineWidth() {
        let zoomCompensation = currentZoomScale < 1.0 ? min(1.8, 1.0 / sqrt(currentZoomScale)) : 1.0
        sealBorderLayer.lineWidth = 4.0 * zoomCompensation
        updateSealPath()
    }

    private func updateSealPath() {
        // Straddle/hug the outer edge of the bubble background instead of sitting inside it.
        let outwardOffset = max(1.0, sealBorderLayer.lineWidth * 0.35)
        let rect = bounds.insetBy(dx: -outwardOffset, dy: -outwardOffset)
        let cornerRadius = 16 + outwardOffset
        let path = UIBezierPath(roundedRect: rect, cornerRadius: cornerRadius)
        sealBorderLayer.frame = bounds
        sealBorderLayer.path = path.cgPath
    }

    private func setStrokeEndImmediate(_ value: CGFloat) {
        traceCurrent = value
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        sealBorderLayer.strokeEnd = value
        CATransaction.commit()
    }

    private func startTrace(to target: CGFloat, duration: CFTimeInterval) {
        stopTraceLink()
        traceFrom = traceCurrent
        traceTo = target
        traceDuration = duration
        traceStartTime = CACurrentMediaTime()

        let link = CADisplayLink(target: self, selector: #selector(stepTrace(_:)))
        link.add(to: .main, forMode: .common)
        traceDisplayLink = link
    }

    private func stopTraceLink() {
        traceDisplayLink?.invalidate()
        traceDisplayLink = nil
    }

    @objc private func stepTrace(_ link: CADisplayLink) {
        let elapsed = CACurrentMediaTime() - traceStartTime
        let rawT = min(max(elapsed / traceDuration, 0), 1)
        let eased = rawT * rawT * (3.0 - 2.0 * rawT)
        let value = traceFrom + (traceTo - traceFrom) * eased
        setStrokeEndImmediate(value)

        if rawT >= 1 {
            stopTraceLink()
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesBegan(touches, with: event)
        guard !isMenuPresented, !isSealed, !isEditingInPlace else { return }
        didCommitActionInMenu = false
        isTracingSealOnHold = true
        startTrace(to: 1.0, duration: 0.72)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesEnded(touches, with: event)
        guard !isMenuPresented, !didCommitActionInMenu, !isSealed, !isEditingInPlace else { return }
        isTracingSealOnHold = false
        startTrace(to: 0.0, duration: 0.24)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        super.touchesCancelled(touches, with: event)
        guard !isMenuPresented, !didCommitActionInMenu, !isSealed, !isEditingInPlace else { return }
        isTracingSealOnHold = false
        startTrace(to: 0.0, duration: 0.24)
    }

    @objc private func handleTap() {
        guard !isSealed, !isEditingInPlace, let thoughtID else { return }
        onTap?(thoughtID)
    }

    @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
        guard !isEditingInPlace, let superview, let thoughtID else { return }
        let translation = gesture.translation(in: superview)

        switch gesture.state {
        case .began:
            stopTraceLink()
            dragStartCenter = center
            superview.bringSubviewToFront(self)
            onPositionBegan?(thoughtID)
        case .changed:
            center = CGPoint(x: dragStartCenter.x + translation.x, y: dragStartCenter.y + translation.y)
            onPositionDragging?(thoughtID, center)
        case .ended, .cancelled:
            onPositionChanged?(thoughtID, center)
            if !isMenuPresented {
                setStrokeEndImmediate(isSealed ? 1.0 : 0.0)
            }
        default:
            break
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        configurationForMenuAtLocation location: CGPoint
    ) -> UIContextMenuConfiguration? {
        guard let thoughtID, !isEditingInPlace else { return nil }
        let currentlySealed = isSealed
        let textToCopy = isEditingInPlace ? textView.text : (label.text ?? "")
        return UIContextMenuConfiguration(identifier: thoughtID as NSCopying, previewProvider: nil) { [weak self] _ in
            let copyAction = UIAction(
                title: "Copy",
                image: UIImage(systemName: "doc.on.doc")
            ) { [weak self] _ in
                guard let self else { return }
                UIPasteboard.general.string = textToCopy
                self.onCopy?(thoughtID)
                self.didCommitActionInMenu = true
                if !self.isSealed {
                    self.setStrokeEndImmediate(0.0)
                }
            }

            let duplicateAction = UIAction(
                title: "Duplicate",
                image: UIImage(systemName: "plus.square.on.square")
            ) { [weak self] _ in
                guard let self else { return }
                self.didCommitActionInMenu = true
                self.onDuplicate?(thoughtID)
            }

            let sealTitle = currentlySealed ? "Unseal" : "Seal"
            let sealImage = UIImage(systemName: currentlySealed ? "lock.open" : "lock")
            let sealAction = UIAction(title: sealTitle, image: sealImage) { [weak self] _ in
                guard let self else { return }
                self.didCommitActionInMenu = true
                if currentlySealed {
                    // Unravel only when the user actually chooses Unseal.
                    self.startTrace(to: 0.0, duration: 0.35)
                }
                self.onToggleSeal?(thoughtID)
            }

            let deleteAction = UIAction(
                title: "Delete",
                image: UIImage(systemName: "trash"),
                attributes: .destructive
            ) { [weak self] _ in
                guard let self else { return }
                self.didCommitActionInMenu = true
                self.onDelete?(thoughtID)
            }

            return UIMenu(children: [copyAction, duplicateAction, sealAction, deleteAction])
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willDisplayMenuFor configuration: UIContextMenuConfiguration,
        animator: UIContextMenuInteractionAnimating?
    ) {
        isMenuPresented = true
        if isSealed {
            isTracingSealOnHold = false
            stopTraceLink()
            setStrokeEndImmediate(1.0)
        } else if abs(traceCurrent - 1.0) > 0.01 {
            let isSealTraceActive = traceDisplayLink != nil && abs(traceTo - 1.0) < 0.01
            if !isSealTraceActive {
                isTracingSealOnHold = true
                startTrace(to: 1.0, duration: 0.28)
            }
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        willEndFor configuration: UIContextMenuConfiguration,
        animator: UIContextMenuInteractionAnimating?
    ) {
        let shouldRetract = !didCommitActionInMenu && !isSealed
        isMenuPresented = false
        isTracingSealOnHold = false

        if shouldRetract {
            startTrace(to: 0.0, duration: 0.24)
        }

        animator?.addCompletion { [weak self] in
            guard let self else { return }
            if self.didCommitActionInMenu {
                if !self.isSealed && self.traceDisplayLink == nil {
                    self.setStrokeEndImmediate(0.0)
                }
            } else if !self.isSealed && self.traceDisplayLink == nil && self.traceCurrent > 0.01 {
                self.setStrokeEndImmediate(0.0)
            }
            self.didCommitActionInMenu = false
        }
    }

    func contextMenuInteraction(
        _ interaction: UIContextMenuInteraction,
        previewForHighlightingMenuWithConfiguration configuration: UIContextMenuConfiguration
    ) -> UITargetedPreview? {
        let outwardOffset = max(1.0, sealBorderLayer.lineWidth * 0.35)
        let margin = outwardOffset + sealBorderLayer.lineWidth + 4
        let expandedRect = bounds.insetBy(dx: -margin, dy: -margin)

        let parameters = UIPreviewParameters()
        parameters.backgroundColor = .clear
        parameters.visiblePath = UIBezierPath(roundedRect: expandedRect, cornerRadius: 16 + margin)
        return UITargetedPreview(view: self, parameters: parameters)
    }
}

struct ContentView_Previews: PreviewProvider {
    static var previews: some View {
        ContentView()
    }
}
