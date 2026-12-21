import Foundation
@testable import ProcessSystem
@testable import ScriptingFeature
import Testing

#if DEBUG
  @Test func `build mixed inline source as one shell script`() throws {
    try ProcessSystem.ProcessInfo.Testing.$mock.withValue(["FOO": "BAR"], operation: {
      let builder = ShellScript.Builder(.testing)
      let input = "/opt/homebrew/bin/yabai -m window --space  1; /opt/homebrew/bin/yabai -m space --focus 1"
      let results = try builder.build(input)

      #expect(results.count == 1)
      #expect(results[0].executableURL == URL(filePath: "/bin/zsh"))
      #expect(results[0].arguments == ["-i", "-l"])
      #expect(results[0].environment?["PATH"]?.contains("homebrew") == true)
      #expect(results[0].environment?["TERM"] == "xterm-256color")
      #expect(results[0].environment?["FOO"] == "BAR")
      #expect(results[0].source == input)
    })
  }

  @Test func `build process shell`() throws {
    try ProcessSystem.ProcessInfo.Testing.$mock.withValue(["FOO": "BAR"], operation: {
      let builder = ShellScript.Builder(.testing)
      let input = "yabai -m window --space  1"
      let results = try builder.build(input)

      #expect(results.count == 1)

      #expect(results[0].executableURL == URL(filePath: "/bin/zsh"))
      #expect(results[0].arguments == ["-i", "-l"])
      #expect(results[0].environment?["PATH"]?.contains("homebrew") == true)
      #expect(results[0].environment?["TERM"] == "xterm-256color")
      #expect(results[0].environment?["FOO"] == "BAR")
      #expect(results[0].source == input)
    })
  }

  @Test func `build process shell with shebang`() throws {
    try ProcessSystem.ProcessInfo.Testing.$mock.withValue(["FOO": "BAR"], operation: {
      let builder = ShellScript.Builder(.testing)
      let input = """
      #!/bin/bash

      yabai -m window --space  1
      """
      let results = try builder.build(input)

      #expect(results.count == 1)

      #expect(results[0].executableURL == URL(filePath: "/bin/bash"))
      #expect(results[0].arguments == [])
      #expect(results[0].environment?["PATH"]?.contains("homebrew") == true)
      #expect(results[0].environment?["TERM"] == "xterm-256color")
      #expect(results[0].environment?["FOO"] == "BAR")
      #expect(results[0].source == input)
    })
  }
#endif
