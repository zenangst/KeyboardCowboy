import Foundation
import Migration
import Testing

@Test(arguments: ["enable", "disable", "toggle"])
func `mode identity comes from the owner, not a saved label or flag`(_ action: String) throws {
  let source = #"""
  {"builtInCommand":{"kind":{"userMode":{"action":"\#(action)","mode":{"id":"m","name":"Old","isEnabled":true}}},
  "meta":{"id":"step","name":"Mode","enabled":false,"delay":1,"variableName":"status"}}}
  """#
  let value = try #require(try V3UserModeCommand.convert(Data(source.utf8), modeIDs: ["m"]))
  #expect(value.action == action && value.modeID == "m")
  #expect(!value.metadata.isEnabled && value.metadata.delay == 1 && value.metadata.variableName == "status")
  #expect(try V3UserModeCommand.convert(Data(source.utf8), modeIDs: ["Old"]) == nil)
  let data = Data(source.utf8)
  let missing = try #require(try V3UserModeCommand.missingReference(data, modeIDs: ["Old"]))
  #expect(missing.action == action && missing.modeID == "m" && missing.metadata == value.metadata)
  #expect(missing.savedName == "Old" && missing.savedEnabled && !missing.metadata.isEnabled)
  #expect(try V3UserModeCommand.missingReference(data, modeIDs: ["m"]) == nil)
  let active = Data(source.replacingOccurrences(of: "false", with: "true").utf8)
  #expect(try V3UserModeCommand.missingReference(active, modeIDs: [])?.metadata.isEnabled == true)
  let extra = source.replacingOccurrences(of: "\"Old\"", with: "\"Old\",\"future\":true")
  #expect(try V3UserModeCommand.convert(Data(extra.utf8), modeIDs: ["m"]) == nil)
  #expect(try V3UserModeCommand.missingReference(Data(extra.utf8), modeIDs: []) == nil)
}
