import CoreGraphics
import Testing
import WindowFeature

private typealias Search = WindowFocus.DirectionalSearch
private let anchor = Search.Window(id: 1, frame: CGRect(x: 200, y: 200, width: 100, height: 100))
private let display = CGRect(x: -100, y: -100, width: 800, height: 800)
private let covering = Search.Window(id: 2, frame: display)

@Test(arguments: Search.Direction.allCases)
func `directional probes advance before testing and use hit identity`(
  direction: WindowFocus.DirectionalSearch
    .Direction,
) throws {
  let expected: [CGPoint] = switch direction {
  case .left: [.init(x: 125, y: 225), .init(x: 75, y: 225)]
  case .right: [.init(x: 425, y: 225), .init(x: 475, y: 225)]
  case .up: [.init(x: 325, y: 150), .init(x: 325, y: 100)]
  case .down: [.init(x: 225, y: 275), .init(x: 225, y: 325)]
  }
  let nearer = Search.Window(id: 3, frame: CGRect(x: 210, y: 210, width: 100, height: 100))
  var points: [CGPoint] = []
  let match = try Search.select(
    from: anchor,
    windows: [anchor, nearer, covering],
    direction: direction,
    visibleFrames: [display],
  ) { point in
    points.append(point)
    return points.count == 1 ? anchor.id : covering.id
  }
  #expect(points == expected)
  #expect(match?.windowID == covering.id)
  #expect(match?.branch == .directHit)
  #expect(match?.direction == direction)
}

@Test func `deadzone uses geometry constraints but still requires exact AX identity`() throws {
  let nested = Search.Window(id: 3, frame: CGRect(x: 210, y: 260, width: 40, height: 35))
  let withinTolerance = Search.Window(id: 4, frame: CGRect(x: 200, y: 202, width: 100, height: 180))
  let aligned = Search.Window(id: 5, frame: CGRect(x: 190, y: 250, width: 150, height: 50))
  let valid = Search.Window(id: 6, frame: CGRect(x: 190, y: 230, width: 150, height: 200))
  let main = CGRect(x: -275, y: 0, width: 1000, height: 700)
  let windows = [nested, withinTolerance, aligned, valid]
  for hit in [nil, 999, nested.id, withinTolerance.id, aligned.id, valid.id] as [CGWindowID?] {
    let match = try Search.select(
      from: anchor,
      windows: windows,
      direction: .down,
      visibleFrames: [display],
      mainDisplayFrame: main,
      deadzoneSpacing: 8,
      maxProbes: 1,
    ) { point in
      #expect(point == CGPoint(x: 225, y: 275))
      return hit
    }
    #expect(match?.windowID == (hit == valid.id ? valid.id : nil))
    #expect(match?.branch == (hit == valid.id ? .constrainedHit : nil))
  }
  let direct = try Search.select(from: anchor, windows: windows, direction: .down, visibleFrames: [display]) { _ in
    nested.id
  }
  #expect(direct?.windowID == nested.id)
}

@Test func `top quarter alignment uses the anchor edges and spacing`() throws {
  for (tiling, direction, point) in [
    (Search.Tiling.topLeft, Search.Direction.down, CGPoint(x: 233, y: 275)),
    (.topRight, .up, CGPoint(x: 267, y: 150)),
  ] {
    var points: [CGPoint] = []
    _ = try Search.select(
      from: anchor,
      windows: [covering],
      direction: direction,
      visibleFrames: [display],
      tiling: tiling,
      spacing: 8,
      maxProbes: 1,
    ) {
      points.append($0)
      return nil
    }
    #expect(points == [point])
  }
}

@Test func `tiled right edge reroutes the next probe downward`() throws {
  let bounds = CGRect(x: 0, y: 0, width: 460, height: 600)
  let target = Search.Window(id: 9, frame: CGRect(x: 400, y: 250, width: 200, height: 200))
  var points: [CGPoint] = []
  let match = try Search.select(
    from: anchor,
    windows: [target],
    direction: .right,
    visibleFrames: [bounds],
    tiling: .left,
  ) { point in
    points.append(point)
    return target.frame.contains(point) ? target.id : nil
  }
  #expect(points == [.init(x: 425, y: 225), .init(x: 425, y: 275)])
  #expect(match?.windowID == target.id)
  #expect(match?.direction == .down)
}

@Test(arguments: [false, true])
func `leftward probe crosses adjacent displays but stops at A gap`(hasGap: Bool) throws {
  let primary = CGRect(x: 0, y: 0, width: 500, height: 500)
  let secondary = CGRect(x: hasGap ? -600 : -500, y: -100, width: 500, height: 500)
  let anchor = Search.Window(id: 1, frame: CGRect(x: 25, y: 200, width: 100, height: 100))
  let target = Search.Window(id: 2, frame: CGRect(x: -250, y: 200, width: 151, height: 100))
  var points: [CGPoint] = []
  let match = try Search.select(
    from: anchor,
    windows: [target],
    direction: .left,
    visibleFrames: [primary, secondary],
  ) { point in
    points.append(point)
    return target.frame.contains(point) ? target.id : nil
  }
  #expect(points == (hasGap ? [] : [.init(x: -50, y: 225), .init(x: -100, y: 225)]))
  #expect(match?.windowID == (hasGap ? nil : target.id))
}

@Test func `right edge with A clipped window does not hit test off display`() throws {
  enum HitError: Error { case outsideDisplay }
  let display = CGRect(x: 0, y: 0, width: 500, height: 500)
  let anchor = Search.Window(id: 1, frame: CGRect(x: 350, y: 150, width: 115, height: 100))
  let clipped = Search.Window(id: 2, frame: CGRect(x: 350, y: 300, width: 300, height: 100))
  let match = try Search.select(
    from: anchor,
    windows: [anchor, clipped],
    direction: .right,
    visibleFrames: [display],
  ) { point in
    guard display.contains(point) else { throw HitError.outsideDisplay }

    return nil
  }
  #expect(match == nil)
}

@Test(arguments: Search.Direction.allCases)
func `forward only focus does not toggle or fall back behind the anchor`(
  direction: WindowFocus.DirectionalSearch
    .Direction,
) throws {
  let offset: CGVector = switch direction {
  case .left: .init(dx: -125, dy: 0)
  case .right: .init(dx: 125, dy: 0)
  case .up: .init(dx: 0, dy: -125)
  case .down: .init(dx: 0, dy: 125)
  }
  let behind = Search.Window(id: 2, frame: anchor.frame.offsetBy(dx: -offset.dx, dy: -offset.dy))
  let aligned = Search.Window(id: 3, frame: anchor.frame)
  for windows in [[anchor, behind], [anchor, behind, aligned]] {
    let miss = try Search.select(
      from: anchor,
      windows: windows,
      direction: direction,
      visibleFrames: [display],
      forwardOnly: true,
      resolveAXIdentity: { _ in
        Issue.record("A window behind the anchor must not be resolved")
        return nil
      },
      hitAt: { _ in
        Issue.record("A search without a window ahead must not probe")
        return nil
      },
    )
    #expect(miss == nil)
  }

  let ahead = Search.Window(id: 4, frame: anchor.frame.offsetBy(dx: offset.dx, dy: offset.dy))
  let match = try Search.select(
    from: anchor,
    windows: [anchor, behind, ahead],
    direction: direction,
    visibleFrames: [display],
    forwardOnly: true,
    resolveAXIdentity: { $0.id },
    hitAt: { _ in nil },
  )
  #expect(match?.windowID == ahead.id)
}

@Test func `up focus does not select a window only diagonally above and left`() throws {
  let anchor = Search.Window(id: 1, frame: CGRect(x: 971, y: 48, width: 1559, height: 1382))
  let windows = [
    Search.Window(id: 2, frame: CGRect(x: 2540, y: 48, width: 1245, height: 1382)),
    Search.Window(id: 3, frame: CGRect(x: -755, y: 744, width: 795, height: 686)),
    Search.Window(id: 4, frame: CGRect(x: 971, y: 48, width: 1559, height: 1382)),
    Search.Window(id: 5, frame: CGRect(x: -219, y: 48, width: 1180, height: 1382)),
    Search.Window(id: 6, frame: CGRect(x: -755, y: 48, width: 795, height: 686)),
  ]
  let match = try Search.select(
    from: anchor,
    windows: windows,
    direction: .up,
    visibleFrames: [CGRect(x: 0, y: 48, width: 2560, height: 1382)],
    forwardOnly: true,
    resolveAXIdentity: { $0.id },
    hitAt: { _ in nil },
  )
  #expect(match == nil)
}

@Test(arguments: Search.Direction.allCases)
func `forward-only fallback skips candidates without perpendicular overlap`(
  direction: WindowFocus.DirectionalSearch.Direction,
) throws {
  let anchor = Search.Window(id: 1, frame: CGRect(x: 400, y: 300, width: 100, height: 100))
  let (aligned, diagonal): (CGRect, CGRect) = switch direction {
  case .left:
    (CGRect(x: 200, y: 310, width: 100, height: 80), CGRect(x: 200, y: 100, width: 100, height: 80))
  case .right:
    (CGRect(x: 600, y: 310, width: 100, height: 80), CGRect(x: 600, y: 500, width: 100, height: 80))
  case .up:
    (CGRect(x: 410, y: 100, width: 80, height: 100), CGRect(x: 100, y: 100, width: 80, height: 100))
  case .down:
    (CGRect(x: 410, y: 600, width: 80, height: 100), CGRect(x: 600, y: 600, width: 80, height: 100))
  }
  let alignedWindow = Search.Window(id: 2, frame: aligned)
  let diagonalWindow = Search.Window(id: 3, frame: diagonal)
  var resolved: [CGWindowID] = []
  let match = try Search.select(
    from: anchor,
    windows: [alignedWindow, diagonalWindow],
    direction: direction,
    visibleFrames: [CGRect(x: 0, y: 0, width: 1000, height: 800)],
    forwardOnly: true,
    resolveAXIdentity: {
      resolved.append($0.id)
      return $0.id == diagonalWindow.id ? $0.id : nil
    },
    hitAt: { _ in nil },
  )
  #expect(match == nil)
  #expect(!resolved.contains(diagonalWindow.id))
}

@Test func `no hit stops at probe limit and invalid geometry does not probe`() throws {
  var points: [CGPoint] = []
  let miss = try Search.select(
    from: anchor,
    windows: [covering],
    direction: .right,
    visibleFrames: [display],
    maxProbes: 2,
  ) {
    points.append($0)
    return nil
  }
  #expect(miss == nil)
  #expect(points == [.init(x: 425, y: 225), .init(x: 475, y: 225)])

  let invalid = Search.Window(id: 4, frame: .infinite)
  for displays in [[CGRect](), [.null], [display]] {
    let windows = displays == [display] ? [invalid] : [covering]
    let match = try Search.select(from: anchor, windows: windows, direction: .right, visibleFrames: displays) { _ in
      Issue.record("Invalid search must not hit-test")
      return nil
    }
    #expect(match == nil)
  }
}

@Test func `cancellation during A hit does not return A selection`() async {
  let task = Task {
    try Search.select(from: anchor, windows: [covering], direction: .right, visibleFrames: [display]) { _ in
      withUnsafeCurrentTask { $0?.cancel() }
      return covering.id
    }
  }
  await #expect(throws: CancellationError.self) { try await task.value }
}
