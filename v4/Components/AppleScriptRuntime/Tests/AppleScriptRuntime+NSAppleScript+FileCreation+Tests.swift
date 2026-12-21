#if DEBUG
  @testable import AppleScriptRuntime
  import Cocoa
  import Testing

  @Test(arguments: [false, true]) func `file creation failure preserves details`(provideErrorPointer: Bool) {
    let url = URL(fileURLWithPath: "/missing/test.scpt")
    AppleScriptRuntime.NSAppleScript.Testing.$mock.withValue(.init(createFile: { _ in false }, createFileError: { _ in
      NSError(domain: "test", code: -43, userInfo: [
        NSLocalizedDescriptionKey: "File unavailable",
        NSLocalizedFailureReasonErrorKey: "File not found",
      ])
    })) {
      var dictionary: NSDictionary?
      do {
        if provideErrorPointer {
          _ = try AppleScriptRuntime.NSAppleScript(.testing, contentsOf: url, error: &dictionary)
        } else {
          _ = try AppleScriptRuntime.NSAppleScript(.testing, contentsOf: url, error: nil)
        }
        Issue.record("Expected file creation to fail")
      } catch let AppleScriptRuntime.NSAppleScript.Error.unableToResolveAppleScriptWithError(path, error) {
        #expect(path == url.absoluteString)
        #expect(error.code == -43)
        #expect(error.localizedDescription == "File unavailable")
        #expect(error.localizedFailureReason == "File not found")
        if provideErrorPointer {
          #expect(dictionary?[Cocoa.NSAppleScript.errorNumber] as? Int == -43)
          #expect(dictionary?[Cocoa.NSAppleScript.errorBriefMessage] as? String == "File unavailable")
        }
      } catch {
        Issue.record("Unexpected error: \(error)")
      }
    }
  }

  @Test func `file creation failure without details retains fallback`() {
    let url = URL(fileURLWithPath: "/missing/test.scpt")
    AppleScriptRuntime.NSAppleScript.Testing.$mock.withValue(.init(createFile: { _ in false })) {
      var dictionary: NSDictionary? = ["stale": true]
      do {
        _ = try AppleScriptRuntime.NSAppleScript(.testing, contentsOf: url, error: &dictionary)
        Issue.record("Expected file creation to fail")
      } catch let AppleScriptRuntime.NSAppleScript.Error.unableToResolveAppleScript(path) {
        #expect(path == url.absoluteString)
        #expect(dictionary == nil)
      } catch {
        Issue.record("Unexpected error: \(error)")
      }
    }
  }
#endif
