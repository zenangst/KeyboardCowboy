import Foundation

/// Rename the old v4 playback field without re-encoding commands or their archives.
enum KeyboardPlaybackMigration {
  static func upgradedFile(_ source: Data) -> Data? {
    typealias Scanner = ConfigurationWriter.LegacyJSONSource
    let oldKey = Data(#""legacy""#.utf8)
    guard let data = Scanner.utf8Data(source), data.range(of: oldKey) != nil else { return nil }

    var scanner = Scanner(data)
    guard let root = scanner.root() else { return nil }

    func fields(_ range: Range<Int>?) -> [String: Range<Int>] {
      range.flatMap { scanner.object(in: $0) } ?? [:]
    }
    func children(_ range: Range<Int>?) -> [Range<Int>] {
      range.flatMap { scanner.array(in: $0) } ?? []
    }
    func oldKeyRange(in sequence: Range<Int>?) -> Range<Int>? {
      guard let sequence else { return nil }

      let object = fields(sequence)
      guard object["layoutPlayback"] == nil, let value = object["legacy"],
            let key = data.range(of: oldKey, options: .backwards, in: sequence.lowerBound ..< value.lowerBound),
            data[key.upperBound ..< value.lowerBound].filter({ ![9, 10, 13, 32].contains($0) }) == Data([58])
      else { return nil }

      return key
    }

    var edits: [Range<Int>] = []
    for configuration in children(fields(root)["configurations"]) {
      for group in children(fields(configuration)["groups"]) {
        for workflow in children(fields(group)["workflows"]) {
          let object = fields(workflow)
          if let marker = oldKeyRange(in: fields(object["importedKeyboardRoute"])["generatedKeyboardSequence"]) {
            edits.append(marker)
          }
          for row in children(object["commands"]) {
            let wrapper = fields(fields(row)["content"])["keyboardSequence"]
            if let command = oldKeyRange(in: fields(wrapper)["_0"]) { edits.append(command) }
          }
        }
      }
    }
    guard !edits.isEmpty else { return nil }

    var updated = data
    for range in edits.sorted(by: { $0.lowerBound > $1.lowerBound }) {
      updated.replaceSubrange(range, with: #""layoutPlayback""#.utf8)
    }
    return updated
  }
}
