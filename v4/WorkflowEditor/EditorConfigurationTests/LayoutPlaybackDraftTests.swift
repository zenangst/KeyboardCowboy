import Commands
import Testing
@testable import WorkflowEditor

@MainActor
struct LayoutPlaybackDraftTests {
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
