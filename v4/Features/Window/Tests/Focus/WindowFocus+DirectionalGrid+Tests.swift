import CoreGraphics
import Testing
import WindowFeature

private typealias Search = WindowFocus.DirectionalSearch

@Test(arguments: Search.Direction.allCases)
func `accordion focus takes the adjacent strip`(direction: WindowFocus.DirectionalSearch.Direction) throws {
  let display = CGRect(x: 0, y: 38, width: 2560, height: 1392)
  let vertical = direction == .up || direction == .down
  let frame = display.insetBy(dx: vertical ? 10 : 34, dy: vertical ? 34 : 10)
  let step: CGFloat = direction == .up || direction == .left ? -24 : 24
  let windows = (0 ... 2).map { index -> Search.Window in
    let offset = step * CGFloat(index - 1)
    return .init(id: CGWindowID(index + 1), frame: frame.offsetBy(dx: vertical ? 0 : offset, dy: vertical ? offset : 0))
  }
  let stacking = [windows[0], windows[2], windows[1]]
  let match = try Search.select(
    from: windows[0], windows: stacking, direction: direction, visibleFrames: [display], forwardOnly: true,
    resolveAXIdentity: { $0.id }, hitAt: { point in stacking.first { $0.frame.contains(point) }?.id },
  )
  #expect(match?.windowID == 2)
}

@Test(arguments: [24, 1358])
func `downward accordion skips an overlay covering the next pane`(offset: Int) throws {
  let display = CGRect(x: 0, y: 38, width: 2560, height: 1392)
  let anchor = Search.Window(id: 1, frame: CGRect(x: 10, y: 48, width: 2540, height: 1348))
  let pane = Search.Window(id: 2, frame: anchor.frame.offsetBy(dx: 0, dy: CGFloat(offset)))
  let overlay = Search.Window(id: 3, frame: pane.frame)
  var resolved: [CGWindowID] = []
  let match = try Search.select(
    from: anchor, windows: [anchor, overlay, pane], direction: .down, visibleFrames: [display], forwardOnly: true,
    resolveAXIdentity: {
      resolved.append($0.id)
      return $0.id == overlay.id ? nil : $0.id
    },
    hitAt: { _ in overlay.id },
  )
  #expect(resolved == [overlay.id, pane.id])
  #expect(match?.windowID == pane.id)
}

@Test func `scroll focus follows visible and clipped columns after scrolling`() throws {
  let display = CGRect(x: 0, y: 38, width: 2560, height: 1402)
  let column = CGRect(x: 10, y: 48, width: 1231, height: 1382)
  let route: [(Search.Direction, CGWindowID)] = [(.right, 2), (.right, 3), (.left, 2), (.left, 1)]
  var focused: CGWindowID = 1
  for (direction, expected) in route {
    let origin: CGFloat = direction == .right ? 10 : -1163
    let windows = (1 ... 3).flatMap { id -> [Search.Window] in
      var frame = column
      frame.origin.x = origin + CGFloat(id - 1) * 1241
      return [.init(id: CGWindowID(id + 10), frame: frame), .init(id: CGWindowID(id), frame: frame)]
    }
    let anchor = try #require(windows.first { $0.id == focused })
    let match = try Search.select(
      from: anchor, windows: windows, direction: direction, visibleFrames: [display], forwardOnly: true,
      resolveAXIdentity: { $0.id > 10 ? nil : $0.id },
      hitAt: { point in windows.first { $0.frame.contains(point) }?.id },
    )
    #expect(match?.windowID == expected)
    focused = expected
  }
}

@Test(arguments: [false, true])
func `directional grid follows every hop even when raises change stacking`(spokes: Bool) throws {
  let display = CGRect(x: -1240, y: 100, width: 1240, height: 950)
  let grid = (0 ..< 9).map { index -> Search.Window in
    let x = display.minX + 50 + CGFloat(index % 3) * 395
    let y = display.minY + 45 + CGFloat(index / 3) * 305
    return .init(id: CGWindowID(index + 1), frame: CGRect(x: x, y: y, width: 330, height: 240))
  }
  // IDs in reading order: 1 2 3 / 4 5 6 / 7 8 9.
  let route: [(Search.Direction, CGWindowID)] = spokes
    ? [(.left, 4), (.right, 5), (.up, 2), (.down, 5), (.right, 6), (.left, 5), (.down, 8), (.up, 5)]
    : [(.right, 2), (.right, 3), (.down, 6), (.down, 9), (.left, 8), (.left, 7), (.up, 4), (.right, 5)]
  var stacking = Array(grid.reversed())
  var anchor = grid[spokes ? 4 : 0]
  for (direction, expected) in route {
    let match = try Search.select(
      from: anchor, windows: stacking, direction: direction, visibleFrames: [display],
      resolveAXIdentity: { $0.id },
      hitAt: { point in
        stacking.first { $0.frame.contains(point) }?.id
      },
    )
    #expect(match?.windowID == expected, "From \(anchor.id), \(direction) should reach \(expected)")
    let selected = try #require(match?.windowID)
    let index = try #require(stacking.firstIndex { $0.id == selected })
    anchor = stacking.remove(at: index)
    stacking.insert(anchor, at: 0)
  }
  #expect(anchor.id == 5)
}
