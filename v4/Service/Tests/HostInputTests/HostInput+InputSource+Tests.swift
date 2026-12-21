#if DEBUG
  import Carbon
  import Commands
  import Foundation
  @testable import HostInput
  import InputSourceSystem
  import KeyCodeSystem
  import Testing

  @MainActor
  private final class Selection {
    static let initialID = "com.apple.keylayout.US"
    static let targetID = "com.apple.keylayout.French"
    let center = NotificationCenter()
    var currentID = initialID
    var requestedID: String?
    var selectionCount = 0
    var pendingID: String?
    var select: () throws -> Void = {}

    var mock: InputSource.Controller.Mock {
      .init(
        current: {
          let current = InputSource.Controller.Testing.source(id: self.currentID, token: self.currentID)
          if let pendingID = self.pendingID {
            self.pendingID = nil
            Task {
              self.currentID = pendingID
              self.center.post(name: HostInput.KeyboardLayoutSession.sourceChanged, object: nil)
            }
          }
          return current
        },
        find: { id, includeAllInstalled in
          self.requestedID = id
          #expect(!includeAllInstalled)
          guard id == Self.targetID else { throw InputSource.Error.failedToFindInputSource(id: id) }

          return InputSource.Controller.Testing.source(id: id, token: id)
        },
        select: { _ in
          self.selectionCount += 1
          try self.select()
        },
      )
    }

    func layouts() throws -> HostInput.KeyboardLayoutSession {
      let us = try KeyCodeSystem.Layout(inputSourceID: Self.initialID)
      let french = try KeyCodeSystem.Layout(inputSourceID: Self.targetID)
      return .init(center: center) { self.currentID == Self.initialID ? us : french }
    }
  }

  @MainActor
  @Test(arguments: [false, true])
  func `input source selection refreshes before typing`(delayed: Bool) async throws {
    let selection = Selection()
    let layouts = try selection.layouts()
    let command = Command.InputSource(inputSourceID: Selection.targetID)
    if delayed {
      selection.select = { selection.pendingID = Selection.targetID }
    } else {
      selection.select = { selection.currentID = Selection.targetID }
    }
    defer { selection.select = {} }

    try await InputSource.Controller.Testing.$mock.withValue(selection.mock) {
      #expect(try await layouts.selectInputSource(command, using: .testing()))
      #expect(selection.requestedID == Selection.targetID)
      var posted: [Int] = []
      let typing = HostInput.textTyping(layouts: layouts) { key, _, _ in posted.append(key) }
      try await typing(.init(input: "a", mode: .typing))
      #expect(posted == [kVK_ANSI_Q, kVK_ANSI_Q])
      #expect(try await !layouts.selectInputSource(command, using: .testing()))
      #expect(selection.selectionCount == 1)
    }
  }

  @MainActor
  @Test(arguments: ["com.apple.keylayout.french", "com.apple.keylayout.French"])
  func `input source unknown and selection failure propagate`(id: String) async throws {
    let selection = Selection()
    let layouts = try selection.layouts()
    selection.select = { throw InputSource.Error.failedToSelect(id: id) }
    await InputSource.Controller.Testing.$mock.withValue(selection.mock) {
      do {
        _ = try await layouts.selectInputSource(.init(inputSourceID: id), using: .testing())
        Issue.record("Expected selection to fail")
      } catch let InputSource.Error.failedToFindInputSource(failedID) {
        #expect(id != Selection.targetID)
        #expect(failedID == id)
        #expect(selection.selectionCount == 0)
      } catch let InputSource.Error.failedToSelect(failedID) {
        #expect(id == Selection.targetID)
        #expect(failedID == id)
        #expect(selection.selectionCount == 1)
      } catch {
        Issue.record("Unexpected error: \(error)")
      }
    }
    #expect(selection.requestedID == id)
    #expect(layouts.layout?.rawValue(for: kVK_ANSI_A) == "a")
  }

  @MainActor
  @Test func `input source notification without matching identity times out`() async throws {
    let selection = Selection()
    let layouts = try selection.layouts()
    selection.select = { selection.center.post(name: HostInput.KeyboardLayoutSession.sourceChanged, object: nil) }
    defer { selection.select = {} }
    await InputSource.Controller.Testing.$mock.withValue(selection.mock) {
      do {
        _ = try await layouts.selectInputSource(
          .init(inputSourceID: Selection.targetID),
          using: .testing(),
          timeout: .zero,
        )
        Issue.record("Expected unconfirmed selection to fail")
      } catch let InputSource.Error.failedToSelect(id) {
        #expect(id == Selection.targetID)
      } catch {
        Issue.record("Unexpected error: \(error)")
      }
    }
  }
#endif
