#import <Cocoa/Cocoa.h>

// Only observe events dispatched to this process. Never read characters or post input.
@interface Witness : NSApplication
@end
@implementation Witness
- (void)finish:(id)sender {
    fprintf(stderr, "FINISH\n");
    [self terminate:sender];
}

- (void)sendEvent:(NSEvent *)event {
    if ((event.type == NSEventTypeKeyDown || event.type == NSEventTypeKeyUp) &&
        self.keyWindow) {
        switch (event.keyCode) {
            case 48: case 2: case 14: {
                CGEventRef cg = event.CGEvent;
                long long tag = cg ? CGEventGetIntegerValueField(cg, kCGEventSourceUserData) : -1;
                fprintf(stderr, "EDGE %hu %s %s\n", event.keyCode,
                        event.type == NSEventTypeKeyDown ? "down" : "up",
                        tag == 0x4B435634 ? "replay" : "other");
                return;
            }
        }
    }
    [super sendEvent:event];
}
@end

int main(void) {
    @autoreleasepool {
        Witness *app = [Witness sharedApplication];
        NSWindow *window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 200, 600, 160)
            styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        window.title = @"Tab delivery — click here and keep this window focused";
        NSTextField *prompt = [NSTextField labelWithString:
            @"Tap D, E, Tab. Hold Tab + tap D, release Tab.\nHold Tab + tap E, release Tab. Tap E, D. Click Finish."];
        prompt.frame = NSMakeRect(20, 80, 560, 60);
        [window.contentView addSubview:prompt];
        NSButton *done = [NSButton buttonWithTitle:@"Finish" target:app action:@selector(finish:)];
        done.frame = NSMakeRect(20, 20, 100, 34);
        [window.contentView addSubview:done];
        for (NSNotificationName name in @[NSWindowDidResignKeyNotification, NSWindowDidBecomeKeyNotification]) {
            [NSNotificationCenter.defaultCenter addObserverForName:name object:window queue:nil
                usingBlock:^(NSNotification *note) {
                    fprintf(stderr, "FOCUS %s\n", [note.name isEqual:NSWindowDidBecomeKeyNotification] ? "in" : "out");
                }];
        }
        [window makeKeyAndOrderFront:nil];
        [app run];
    }
    return 0;
}
