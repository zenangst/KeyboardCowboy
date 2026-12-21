import ScriptingFeature
import Testing

@Test @MainActor func `consumer can construct and clear apple script executor`() {
  let executor = AppleScript.Executor(.production)
  executor.clearCache()
}
