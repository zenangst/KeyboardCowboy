import Foundation

/// Remove only the retired application option. Other fields, including opaque JSON numbers, stay byte-for-byte intact.
enum ApplicationModifierMigration {
  typealias Scanner = ConfigurationWriter.LegacyJSONSource
  private typealias Replacement = (Range<Int>, Data)

  static func archive(_ source: LegacyJSON) throws -> LegacyJSON? {
    let data = Data(source.source.utf8)
    var scanner = Scanner(data)
    guard let root = scanner.root(), let envelope = scanner.object(in: root), envelope.count == 1,
          let application = envelope["applicationCommand"],
          let (range, bytes) = try replacement(in: application, data: data, scanner: &scanner, canonical: false)
    else { return nil }

    var updated = data
    updated.replaceSubrange(range, with: bytes)
    return String(data: updated, encoding: .utf8).map(LegacyJSON.init)
  }

  private static func replacement(
    in application: Range<Int>,
    data: Data,
    scanner: inout Scanner,
    canonical: Bool,
  ) throws -> Replacement? {
    guard let fields = scanner.object(in: application), let range = fields["modifiers"],
          let names = try? JSONDecoder().decode([String].self, from: data.subdata(in: range)),
          names.contains("addToStage") else { return nil }

    let remaining = names.filter { $0 != "addToStage" }
    if !remaining.isEmpty { return try (range, JSONEncoder().encode(canonical ? Set(remaining).sorted() : remaining)) }

    // The canonical encoder omits an empty modifier set.
    if let previous = fields.values.filter({ $0.upperBound < range.lowerBound }).map(\.upperBound).max() {
      return (previous ..< range.upperBound, Data())
    }
    var end = range.upperBound
    if fields.count > 1 {
      guard let comma = data[end ..< application.upperBound].firstIndex(of: 0x2C) else { return nil }

      end = comma + 1
    }
    return (application.lowerBound + 1 ..< end, Data())
  }

  static func upgradedFile(_ source: Data) throws -> Data? {
    guard let data = Scanner.utf8Data(source),
          data.range(of: Data("addToStage".utf8)) != nil || data.range(of: Data(#"\u"#.utf8)) != nil else { return nil }

    var scanner = Scanner(data)
    guard let root = scanner.root(), let fields = scanner.object(in: root),
          let configs = fields["configurations"] else { return nil }

    var edits: [Replacement] = []
    var needsReview = false
    for config in scanner.array(in: configs) ?? [] {
      for group in children(config, "groups", scanner: &scanner) {
        for workflow in children(group, "workflows", scanner: &scanner) {
          let result = try migrate(
            workflow,
            data: data,
            scanner: &scanner,
          )
          edits += result.edits
          needsReview = needsReview || result.needsReview
        }
      }
    }
    guard !edits.isEmpty else { return nil }

    if needsReview, let review = fields["requiresActivationReview"] { edits.append((review, Data("true".utf8))) }
    var updated = data
    for (range, bytes) in edits.sorted(by: { $0.0.lowerBound > $1.0.lowerBound }) {
      updated.replaceSubrange(range, with: bytes)
    }
    return updated
  }

  private static func children(_ parent: Range<Int>, _ key: String, scanner: inout Scanner) -> [Range<Int>] {
    guard let value = scanner.object(in: parent)?[key] else { return [] }

    return scanner.array(in: value) ?? []
  }

  private static func migrate(
    _ workflow: Range<Int>,
    data: Data,
    scanner: inout Scanner,
  ) throws -> (edits: [Replacement], needsReview: Bool) {
    guard let fields = scanner.object(in: workflow) else { return ([], false) }

    var edits: [Replacement] = []
    var needsReview = false
    if let route = fields["importedKeyboardRoute"], let app = scanner.object(in: route)?["application"],
       let edit = try replacement(in: app, data: data, scanner: &scanner, canonical: true) { edits.append(edit) }
    for row in children(workflow, "commands", scanner: &scanner) {
      needsReview = try migrate(row, data: data, scanner: &scanner, edits: &edits) || needsReview
    }
    let saved = try? JSONDecoder().decode(ConfigurationDocument.Workflow.self, from: data.subdata(in: workflow))
    return (edits, needsReview || (!edits.isEmpty && saved?.hasExplicitActivation == true))
  }

  private static func migrate(
    _ row: Range<Int>,
    data: Data,
    scanner: inout Scanner,
    edits: inout [Replacement],
  ) throws -> Bool {
    guard let fields = scanner.object(in: row), let content = fields["content"],
          let kinds = scanner.object(in: content), kinds.count == 1 else { return false }

    if let wrapper = kinds["application"], let app = scanner.object(in: wrapper)?["_0"],
       let edit = try replacement(in: app, data: data, scanner: &scanner, canonical: true) { edits.append(edit) }
    guard let kind = fields["kind"],
          (try? JSONDecoder().decode(String.self, from: data.subdata(in: kind))) == "applicationCommand",
          let raw = fields["legacyPayload"],
          let original = try? JSONDecoder().decode(LegacyJSON.self, from: data.subdata(in: raw)),
          let updated = try archive(original) else { return false }

    try edits.append((raw, JSONEncoder().encode(updated)))
    return try migratePeek(
      (original, updated),
      content: content,
      kinds: kinds,
      scanner: &scanner,
      edits: &edits,
    )
  }

  private static func migratePeek(
    _ archives: (original: LegacyJSON, updated: LegacyJSON),
    content: Range<Int>,
    kinds: [String: Range<Int>],
    scanner: inout Scanner,
    edits: inout [Replacement],
  ) throws -> Bool {
    guard let unsupported = kinds["unsupported"], scanner.object(in: unsupported)?.isEmpty == true,
          Scanner.hasUniqueObjectKeys(in: Data(archives.original.source.utf8)),
          let envelope = try? JSONSerialization.jsonObject(with: Data(archives.updated.source.utf8)) as? [String: Any],
          let app = envelope["applicationCommand"] as? [String: Any], app["action"] as? String == "peek",
          case let .application(peek) = ConfigurationReader.parseCommandContent(
            kind: "applicationCommand",
            payload: app,
          ) else { return false }

    try edits.append((
      content,
      JSONEncoder().encode(ConfigurationDocument.CommandRow.Content.application(peek)),
    ))
    return true
  }
}
