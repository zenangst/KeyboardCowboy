import Foundation
import Migration
import Testing

@Test func `snippet conversion keeps only complete unambiguous triggers`() throws {
  let source = #"{"snippet":{"id":"s","text":"  Text\r\n"}}"#
  let result = try #require(try V3SnippetTrigger.convert(Data(source.utf8)))
  #expect(result.id == "s" && result.text == "  Text\r\n")
  for invalid in [
    #"{"snippet":{"id":"s","text":"x","extra":"y"}}"#,
    #"{"snippet":{"text":"x"}}"#,
    #"{"snippet":{"id":"s","text":""}}"#,
    #"{"snippet":{"id":"s","text":"x"},"application":[]}"#,
  ] {
    #expect(try V3SnippetTrigger.convert(Data(invalid.utf8)) == nil)
  }
}
