//
//  Thought.swift
//  Thoughts
//
//  Created by GLM & Gemini on 12/29/26.
//
import Foundation
import CoreGraphics

struct Thought: Identifiable, Hashable, Codable {
    let id: UUID
    var text: String
    var position: CGPoint

    init(
        id: UUID = UUID(),
        text: String,
        position: CGPoint = CGPoint(x: 2000, y: 2000)
    ) {
        self.id = id
        self.text = text
        self.position = position
    }
}
