#import "SpaceMoveBridge.h"
#import <Foundation/Foundation.h>
#import <dlfcn.h>
#import <mach-o/loader.h>
#import <mach-o/nlist.h>

@interface NSObject (KCSpaceMoveOperation)
- (instancetype)initWithWindows:(NSArray *)windows spaceID:(uint64_t)space;
@end

// The macOS 27 window-management bridge is local to SkyLight, not a dlsym export.
// Look up only this exact symbol, in the loaded image's own symbol table.
// Protocol reference: yabai's space_manager_move_window_to_space.
static void *findMoveBridge(void *exportedSymbol) {
  Dl_info image;
  if (exportedSymbol == NULL || !dladdr(exportedSymbol, &image)) return NULL;

  const struct mach_header_64 *header = image.dli_fbase;
  if (header->magic != MH_MAGIC_64) return NULL;

  const struct segment_command_64 *text = NULL, *linkedit = NULL;
  const struct symtab_command *table = NULL;
  const uint8_t *bytes = (const uint8_t *)(header + 1);
  size_t remaining = header->sizeofcmds;
  for (uint32_t i = 0; i < header->ncmds; i++) {
    if (remaining < sizeof(struct load_command)) return NULL;
    const struct load_command *load = (const void *)bytes;
    if (load->cmdsize < sizeof(*load) || load->cmdsize > remaining) return NULL;
    if (load->cmd == LC_SEGMENT_64 && load->cmdsize >= sizeof(struct segment_command_64)) {
      const struct segment_command_64 *segment = (const void *)load;
      if (strncmp(segment->segname, SEG_TEXT, sizeof(segment->segname)) == 0) text = segment;
      if (strncmp(segment->segname, SEG_LINKEDIT, sizeof(segment->segname)) == 0) linkedit = segment;
    } else if (load->cmd == LC_SYMTAB && load->cmdsize >= sizeof(struct symtab_command)) {
      table = (const void *)load;
    }
    bytes += load->cmdsize;
    remaining -= load->cmdsize;
  }
  if (text == NULL || linkedit == NULL || table == NULL ||
      table->symoff < linkedit->fileoff || table->stroff < linkedit->fileoff ||
      table->symoff - linkedit->fileoff + (uint64_t)table->nsyms * sizeof(struct nlist_64) > linkedit->filesize ||
      table->stroff - linkedit->fileoff + table->strsize > linkedit->filesize) return NULL;

  uintptr_t slide = (uintptr_t)header - text->vmaddr;
  uintptr_t fileBase = linkedit->vmaddr + slide - linkedit->fileoff;
  const struct nlist_64 *symbols = (const void *)(fileBase + table->symoff);
  const char *strings = (const void *)(fileBase + table->stroff);
  const char name[] = "__ZL54SLSPerformAsynchronousBridgedWindowManagementOperationP47SLSAsynchronousBridgedWindowManagementOperation";
  for (uint32_t i = 0; i < table->nsyms; i++) {
    uint32_t offset = symbols[i].n_un.n_strx;
    uint64_t address = symbols[i].n_value;
    if (offset >= table->strsize || table->strsize - offset < sizeof(name) ||
        (symbols[i].n_type & N_TYPE) != N_SECT ||
        address < text->vmaddr || address - text->vmaddr >= text->vmsize) continue;
    if (memcmp(strings + offset, name, sizeof(name)) == 0) return (void *)(address + slide);
  }
  return NULL;
}

bool KCSendWindowToSpace(uint32_t window, uint64_t space) {
  if (window == 0 || space == 0) return false;

  void *sky = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_LAZY | RTLD_LOCAL);
  if (sky == NULL) return false;

  void (*sendOperation)(id) = findMoveBridge(dlsym(sky, "SLSMainConnectionID"));
  Class type = NSClassFromString(@"SLSBridgedMoveWindowsToManagedSpaceOperation");
  bool submitted = false;
  if (sendOperation != NULL && [type instancesRespondToSelector:@selector(initWithWindows:spaceID:)]) {
    id operation = [[type alloc] initWithWindows:@[@(window)] spaceID:space];
    if (operation != nil) {
      sendOperation(operation);
      submitted = true;
    }
#if !__has_feature(objc_arc)
    [operation release];
#endif
  }
  dlclose(sky);
  return submitted;
}
