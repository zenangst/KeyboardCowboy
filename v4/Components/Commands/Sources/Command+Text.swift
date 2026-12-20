import Foundation

public extension Command {
  struct Text: Codable, Hashable, Sendable {
    public enum Kind: Codable, Hashable, Sendable { case insertText(Insertion) }
    public let kind: Kind

    public init(kind: Kind) {
      self.kind = kind
    }

    public struct Insertion: MetaDataProviding {
      public enum Mode: String, Codable, CaseIterable,
        Sendable { case instant = "Instant", paste = "Paste", typing = "Typing" }
      public enum Action: String, Codable, Sendable { case insertEnter }

      public let input: String
      public let mode: Mode
      public let actions: Set<Action>
      public var meta: Metadata

      public init(input: String, mode: Mode = .instant, actions: Set<Action> = [], meta: Metadata = .init()) {
        self.input = input
        self.mode = mode
        self.actions = actions
        self.meta = meta
      }

      public init(from decoder: any Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        input = try fields.decode(String.self, forKey: .input)
        mode = try fields.decodeIfPresent(Mode.self, forKey: .mode) ?? .instant
        actions = try fields.decodeIfPresent(Set<Action>.self, forKey: .actions) ?? []
        meta = try fields.decode(Metadata.self, forKey: .meta)
      }

      public var isValid: Bool {
        input.utf8.count <= 16384 && !input.utf8.contains(0) && (mode != .typing || input.count <= 256)
      }

      /// TextTyping emits Return for Unicode line and paragraph separators as well as CR/LF.
      public var permitsKeyboardInsertion: Bool {
        actions
          .isEmpty &&
          (mode != .typing || !input.unicodeScalars
            .contains(where: CharacterSet.controlCharacters.union(.newlines).contains))
      }
    }
  }
}
