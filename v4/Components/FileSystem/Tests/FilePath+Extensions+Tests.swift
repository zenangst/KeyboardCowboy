import Cocoa
import FileSystem
import System
import Testing

@Test func `file path expands tilde`() {
  let path = FilePath("~/Documents")

  #expect(
    path.path == ("~/Documents" as NSString).expandingTildeInPath,
  )
}
