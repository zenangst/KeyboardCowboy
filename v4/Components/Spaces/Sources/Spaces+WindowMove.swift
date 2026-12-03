import CoreGraphics
import Darwin
import Foundation
import MachO
import ObjectiveC

public extension Spaces {
  /// Requests a move using the macOS 27 window-management bridge. Verify membership after submission.
  @MainActor
  static func submitWindowMove(_ window: CGWindowID, to destination: UInt64) -> Bool {
    guard isSupported, window != 0, destination != 0,
          let sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL)
    else { return false }

    defer { dlclose(sky) }
    guard let anchor = dlsym(sky, "SLSMainConnectionID"),
          let bridge = WindowMoveBridge.resolve(inImageContaining: anchor),
          let operation = WindowMoveBridge.makeOperation(window: window, destination: destination) else { return false }

    typealias Submit = @convention(c) (AnyObject) -> Void
    unsafeBitCast(bridge, to: Submit.self)(operation)
    return true
  }
}

private enum WindowMoveBridge {
  static func makeOperation(window: CGWindowID, destination: UInt64) -> AnyObject? {
    let alloc = sel_registerName("alloc")
    let initialize = sel_registerName("initWithWindows:spaceID:")
    guard let type = NSClassFromString("SLSBridgedMoveWindowsToManagedSpaceOperation"),
          let allocMethod = class_getClassMethod(type, alloc),
          let initMethod = class_getInstanceMethod(type, initialize) else { return nil }

    typealias Allocate = @convention(c) (AnyClass, Selector) -> Unmanaged<AnyObject>?
    typealias Initialize = @convention(c) (AnyObject, Selector, NSArray, UInt64) -> Unmanaged<AnyObject>?
    let allocate = unsafeBitCast(method_getImplementation(allocMethod), to: Allocate.self)
    let construct = unsafeBitCast(method_getImplementation(initMethod), to: Initialize.self)
    guard let instance = allocate(type, alloc) else { return nil }

    // Objective-C init consumes alloc's +1 and returns the initialized object at +1.
    return construct(instance.takeUnretainedValue(), initialize, [NSNumber(value: window)] as NSArray, destination)?
      .takeRetainedValue()
  }

  // SkyLight keeps this bridge local rather than exporting it via dlsym.
  // Protocol reference: yabai's space_manager_move_window_to_space.
  static func resolve(inImageContaining exportedSymbol: UnsafeRawPointer) -> UnsafeRawPointer? {
    var image = Dl_info()
    guard dladdr(exportedSymbol, &image) != 0, let base = image.dli_fbase else { return nil }

    let header = base.load(as: mach_header_64.self)
    guard header.magic == MH_MAGIC_64 else { return nil }

    var text: segment_command_64?
    var linkedit: segment_command_64?
    var table: symtab_command?
    var command = UnsafeRawPointer(base.advanced(by: MemoryLayout<mach_header_64>.size))
    var remaining = Int(header.sizeofcmds)
    for _ in 0 ..< header.ncmds {
      guard remaining >= MemoryLayout<load_command>.size else { return nil }

      let load = command.loadUnaligned(as: load_command.self)
      let size = Int(load.cmdsize)
      guard size >= MemoryLayout<load_command>.size, size <= remaining else { return nil }

      if load.cmd == LC_SEGMENT_64, size >= MemoryLayout<segment_command_64>.size {
        let segment = command.loadUnaligned(as: segment_command_64.self)
        if hasName(segment, SEG_TEXT) { text = segment }
        if hasName(segment, SEG_LINKEDIT) { linkedit = segment }
      } else if load.cmd == LC_SYMTAB, size >= MemoryLayout<symtab_command>.size {
        table = command.loadUnaligned(as: symtab_command.self)
      }
      command = command.advanced(by: size)
      remaining -= size
    }
    guard let text, let linkedit, let table, linkedit.vmaddr >= text.vmaddr,
          let linkeditOffset = Int(exactly: linkedit.vmaddr - text.vmaddr),
          UInt64(table.symoff) >= linkedit.fileoff, UInt64(table.stroff) >= linkedit.fileoff
    else { return nil }

    let stride = MemoryLayout<nlist_64>.stride
    let symbolsOffset = UInt64(table.symoff) - linkedit.fileoff
    let stringsOffset = UInt64(table.stroff) - linkedit.fileoff
    guard symbolsOffset + UInt64(table.nsyms) * UInt64(stride) <= linkedit.filesize,
          stringsOffset + UInt64(table.strsize) <= linkedit.filesize else { return nil }

    let segment = UnsafeRawPointer(base.advanced(by: linkeditOffset))
    let symbols = segment.advanced(by: Int(symbolsOffset))
    let strings = segment.advanced(by: Int(stringsOffset))
    let name = "__ZL54SLSPerformAsynchronousBridgedWindowManagementOperationP47SLSAsynchronousBridgedWindowManagementOperation"
    return name.utf8CString.withUnsafeBufferPointer { name in
      guard let bytes = name.baseAddress else { return nil }

      for i in 0 ..< Int(table.nsyms) {
        let symbol = symbols.loadUnaligned(fromByteOffset: i * stride, as: nlist_64.self)
        let offset = Int(symbol.n_un.n_strx)
        guard offset + name.count <= Int(table.strsize), symbol.n_type & UInt8(N_TYPE) == N_SECT,
              symbol.n_value >= text.vmaddr, symbol.n_value - text.vmaddr < text.vmsize,
              let address = Int(exactly: symbol.n_value - text.vmaddr),
              memcmp(strings.advanced(by: offset), bytes, name.count) == 0 else { continue }

        return UnsafeRawPointer(base.advanced(by: address))
      }
      return nil
    }
  }

  private static func hasName(_ segment: segment_command_64, _ name: String) -> Bool {
    withUnsafeBytes(of: segment.segname) { bytes in
      guard let start = bytes.baseAddress else { return false }

      return strncmp(start.assumingMemoryBound(to: CChar.self), name, bytes.count) == 0
    }
  }
}
