import Foundation
import Migration
import Testing

@Test func `text metadata uses only the insert payload unless outer metadata is present`() {
  let meta: [String: Any] = ["id": "e\u{301} ", "enabled": false, "notification": "capsule"]
  var fields: [String: Any] = ["kind": ["insertText": ["_0": ["meta": meta]]]]
  let nested = V3CommandEnvelope.metadata(kind: "textCommand", fields: fields)
  #expect((nested["id"] as? String)?.utf8.elementsEqual("e\u{301} ".utf8) == true)
  #expect(nested["enabled"] as? Bool == false)
  #expect(V3CommandEnvelope.hasKnownNotification(nested))
  #expect(V3CommandEnvelope.metadata(kind: "scriptCommand", fields: fields).isEmpty)
  for option: Any in [false, "unknown", ["bezel"]] {
    fields["meta"] = ["notification": option]
    let outer = V3CommandEnvelope.metadata(kind: "textCommand", fields: fields)
    #expect(outer["id"] == nil && !V3CommandEnvelope.hasKnownNotification(outer))
  }
  #expect(V3CommandEnvelope.hasKnownNotification(["notification": NSNull()]))
  #expect(V3CommandEnvelope.hasKnownNotification([:]))
}

@Test func `command envelopes require a single matching key and exact nested fields`() throws {
  struct Payload: Codable {
    struct Meta: Codable { let variableName: String }
    let meta: Meta
  }
  let input = Data(#"{"scriptCommand":{"meta":{"variableName":"result"}}}"#.utf8)
  let saved = try V3CommandEnvelope.exact(input, key: "scriptCommand", as: Payload.self)
  #expect(saved?.meta.variableName == "result")
  #expect(V3CommandEnvelope.scriptOutputName(input) == "result")
  #expect(try V3CommandEnvelope.exact(input, key: "other", as: Payload.self) == nil)
  for source in [
    #"{"scriptCommand":{"meta":{"variableName":"result","future":null}}}"#,
    #"{"scriptCommand":{"meta":{"variableName":"result"}},"other":{"meta":{"variableName":"result"}}}"#,
  ] {
    #expect(try V3CommandEnvelope.exact(Data(source.utf8), key: "scriptCommand", as: Payload.self) == nil)
  }
}

@Test func `archived notifications distinguish missing null malformed and changed options`() {
  let key = "keyboardCommand"
  let saved = Data(#"{"keyboardCommand":{"meta":{"notification":"bezel"}}}"#.utf8)
  #expect(V3CommandEnvelope.preservesNotification(saved, key: key, current: .bezel))
  #expect(!V3CommandEnvelope.preservesNotification(saved, key: key, current: .capsule))
  #expect(!V3CommandEnvelope.preservesNotification(saved, key: key, current: nil))
  for meta in ["{}", #"{"notification":null}"#, #"{"notification":false}"#] {
    let data = Data(#"{"keyboardCommand":{"meta":\#(meta)}}"#.utf8)
    #expect(V3CommandEnvelope.preservesNotification(data, key: key, current: nil) == !meta.contains("false"))
    #expect(!V3CommandEnvelope.preservesNotification(data, key: key, current: .bezel))
  }
}
