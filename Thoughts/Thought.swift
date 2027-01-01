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
    var groupID: UUID?

    enum CodingKeys: String, CodingKey {
        case id
        case text
        case position
        case isSealed
        case groupID
    }

    init(
        id: UUID = UUID(),
        text: String,
        position: CGPoint = CGPoint(x: 2000, y: 2000),
        isSealed: Bool = false,
        groupID: UUID? = nil
    ) {
        self.id = id
        self.text = text
        self.position = position
        self.isSealed = isSealed
        self.groupID = groupID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        text = try container.decode(String.self, forKey: .text)
        position = try container.decodeIfPresent(CGPoint.self, forKey: .position) ?? CGPoint(x: 2000, y: 2000)
        isSealed = try container.decodeIfPresent(Bool.self, forKey: .isSealed) ?? false
        groupID = try container.decodeIfPresent(UUID.self, forKey: .groupID)
    }
}
