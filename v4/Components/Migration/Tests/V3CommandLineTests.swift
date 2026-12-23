import Foundation
import Migration
import Testing

@Test func `Command Line draft retains exact argument value and metadata`() throws {
  let source = Data(#"""
  {"builtInCommand":{"kind":{"commandLine":{"action":{"argument":{"contents":"  inert\r\n$VALUE e\u0301  "}}}},
  "meta":{"id":"line","name":"Open Command Line","enabled":true}}}
  """#.utf8)
  let command = try #require(try V3CommandLine.convert(source))

  #expect(command.argument == "  inert\r\n$VALUE e\u{301}  ")
  #expect(command.meta.id == "line" && command.meta.name == "Open Command Line" && command.meta.isEnabled)
}

@Test func `Command Line draft rejects unknown fields and missing identity`() throws {
  let invalid = [
    #"""
    {"builtInCommand":{"kind":{"commandLine":{"action":{"argument":{"contents":"x","future":true}}}},
    "meta":{"id":"line","name":"","enabled":true}}}
    """#,
    #"""
    {"builtInCommand":{"kind":{"commandLine":{"action":{"argument":{"contents":""}},"options":{"shell":true}}},
    "meta":{"id":"line","name":"","enabled":true}}}
    """#,
    #"""
    {"builtInCommand":{"kind":{"commandLine":{"action":{"argument":{"contents":""}}}},
    "meta":{"id":"","name":"","enabled":true}}}
    """#,
  ]
  for source in invalid {
    #expect(try V3CommandLine.convert(Data(source.utf8)) == nil)
  }
}
