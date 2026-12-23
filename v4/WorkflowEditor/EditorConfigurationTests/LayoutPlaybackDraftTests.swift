import Commands
import Testing
@testable import WorkflowEditor

@MainActor
struct LayoutPlaybackDraftTests {
  @Test func `fixed key identity stays with a reordered and edited stroke`() throws {
    var strokes = [
      SentKeystrokeFields.Stroke(keyCode: 36, savedModifiers: nil, shortcutID: "return"),
      SentKeystrokeFields.Stroke(keyCode: 48, shortcutID: "tab"),
    ]
    strokes.swapAt(0, 1)
    strokes[1].keyCode = 49
    strokes[0].modifiers.append(.control)
    let keys = try #require(SentKeystrokeFields.validKeys(in: strokes))
    #expect(keys[1] == .init(keyCode: 49, modifiers: nil, shortcutID: "return"))
    #expect(keys[0] == .init(keyCode: 48, modifiers: [.control], shortcutID: "tab"))
    #expect(SentKeystrokeFields.validKeys(in: [strokes[0], strokes[0]]) == nil)
  }

  @Test func `notified key identity follows edits and reordering rather than the slot`() throws {
    var keys = [
      LayoutPlaybackFields.KeyDraft(.init(label: "a", modifiers: [.rightOption], shortcutID: "first")),
      LayoutPlaybackFields.KeyDraft(.init(label: "b", modifiers: nil, shortcutID: "second")),
    ]
    keys.swapAt(0, 1)
    keys[0].key.label = "e"
    keys[1].key.label = "c"
    keys.append(.init(label: "d"))
    let playback = try #require(LayoutPlaybackFields.validPlayback(keys: keys, iterations: 1))
    #expect(playback.keys.map(\.shortcutID) == ["second", "first", nil])
    #expect(playback.keys[0] == .init(label: "e", modifiers: nil, shortcutID: "second"))
    keys[0].key.modifiers.append(.shift)
    #expect(keys[0].key.modifiers == [.shift])
    #expect(playback.keys[1].label == "c" && playback.keys[1].modifiers == [.rightOption])
    #expect(LayoutPlaybackFields.validPlayback(keys: [keys[0], keys[0]], iterations: 1) == nil)
  }

  @Test func `manual key element draft requires an exact identifier match`() {
    var values = DetailSplit.CommandsSection.Values()
    values.buttonRole = .wildcard
    values.buttonProperty = .identifier
    values.input = "com.example.confirm"

    #expect(values.canSave(.uiElementButton(standalone: false, manualChain: true)))
    values.input = ""
    #expect(!values.canSave(.uiElementButton(standalone: false, manualChain: true)))
  }

  @Test func `Layout playback validation preserves labels modifier order and iterations`() throws {
    let keys = [
      LayoutPlaybackFields.KeyDraft(.init(label: "é", modifiers: [.rightOption, .shift])),
      LayoutPlaybackFields.KeyDraft(.init(label: "⇥", modifiers: [.command])),
    ]

    let playback = try #require(LayoutPlaybackFields.validPlayback(keys: keys, iterations: 3))
    #expect(playback.keys == keys.map(\.key))
    #expect(playback.keys.map(\.label) == ["é", "⇥"])
    #expect(playback.keys[0].modifiers == [.rightOption, .shift])
    #expect(playback.iterations == 3)
    #expect(LayoutPlaybackFields.validPlayback(keys: [.init(label: "bad label")], iterations: 1) == nil)
  }
}
