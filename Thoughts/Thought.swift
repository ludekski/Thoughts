//
//  Thought.swift
//  Thoughts
//
//  Created by GLM & Gemini on 12/29/26.
//
import Foundation

/// A single captured thought.
/// Slice 1: in-memory only — no persistence yet.
struct Thought: Identifiable, Hashable {
    let id = UUID()
    var text: String
    var position: CGPoint // in canvas/world coordinates
}
