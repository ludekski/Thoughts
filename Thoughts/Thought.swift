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
    var isSealed: Bool

    init(
        id: UUID = UUID(),
        text: String,
        position: CGPoint = CGPoint(x: 2000, y: 2000),
        isSealed: Bool = false
    ) {
        self.id = id
        self.text = text
        self.position = position
        self.isSealed = isSealed
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case text
        case position
        case isSealed
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        position = try container.decode(CGPoint.self, forKey: .position)
        isSealed = try container.decodeIfPresent(Bool.self, forKey: .isSealed) ?? false
    }
}
