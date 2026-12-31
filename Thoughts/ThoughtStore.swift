//
//  ThoughtStore.swift
//  Thoughts
//
//  Created by Gemini on 12/29/26.
//

import Foundation

enum ThoughtStore {
    private static var fileURL: URL {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let folder = base.appendingPathComponent("Thoughts", isDirectory: true)
        if !fm.fileExists(atPath: folder.path) {
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        return folder.appendingPathComponent("thoughts.json")
    }

    static func load() -> [Thought] {
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        do {
            let data = try Data(contentsOf: url)
            return try JSONDecoder().decode([Thought].self, from: data)
        } catch {
            return []
        }
    }

    static func save(_ thoughts: [Thought]) {
        let url = fileURL
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            let data = try encoder.encode(thoughts)
            try data.write(to: url, options: [.atomic])
        } catch {
            // Keep UI responsive; optionally surface diagnostics in Debug builds.
        }
    }
}
