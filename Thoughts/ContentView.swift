//
//  ContentView.swift
//  Thoughts
//
//  Created by GLM on 12/29/26.
//

import SwiftUI

/// Slice 1: an empty canvas.
/// - Tap anywhere to open an inline composer and type a short thought.
/// - Committed thoughts appear as simple borderless bubbles.
/// - Long-press a bubble to delete it.
/// - Tap away (or hit return) to commit. No persistence, zooming, or sealing yet.
struct ContentView: View {
    @State private var thoughts: [Thought] = []
    @State private var isEditing = false
    @State private var draft = ""
    @FocusState private var draftFieldFocused: Bool

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color(uiColor: .systemBackground)
                .ignoresSafeArea()

            bubbles

            if isEditing {
                composer
                    .transition(.opacity.combined(with: .move(edge: .top)))
            }
            if thoughts.isEmpty && !isEditing {
                hint
            }
        }
        .animation(.easeOut(duration: 0.15), value: isEditing)
        .animation(.easeOut(duration: 0.15), value: thoughts)
    }

    /// Captured thoughts as borderless bubbles, flowing from the top-left.
    private var bubbles: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(thoughts) { thought in
                    Text(thought.text)
                        .font(.body)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(uiColor: .secondarySystemBackground))
                        )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .contextMenu {
                            Button(role: .destructive) {
                                deleteThought(thought)
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, isEditing ? 84 : 16) // leave room for the composer
            .padding(.bottom, 32)
        }
        .contentShape(Rectangle())
        .onTapGesture {
            if isEditing { commitDraft() } else { startEditing() }
        }
    }

    /// Inline composer bubble pinned to the top of the canvas.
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
        .background(Capsule().fill(Color(uiColor: .secondarySystemBackground)))
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .onAppear { draftFieldFocused = true }
    }

    /// Empty-state hint, centered. Not tappable, so taps pass through.
    private var hint: some View {
        Text("Tap anywhere to capture a thought.")
            .font(.callout)
            .foregroundColor(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .allowsHitTesting(false)
    }

    private func startEditing() {
        draft = ""
        isEditing = true
        draftFieldFocused = true
    }

    private func commitDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if !text.isEmpty {
            thoughts.append(Thought(text: text))
        }
        draft = ""
        isEditing = false
        draftFieldFocused = false
    }

    private func deleteThought(_ thought: Thought) {
        thoughts.removeAll { $0.id == thought.id }
    }
}
