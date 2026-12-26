# Space membership wake probe

Throwaway diagnostic for whether SkyLight notifications 1325 and 1326 can prompt earlier verification of a fixture window's membership. A matching notification schedules a read; only an exact singleton destination from `SLSCopySpacesForWindows` confirms membership. The probe does not require an add/remove pair or measure active-Space arrival.

## Offline check

From `v4`:

```sh
swift -swift-version 6 Scripts/SpaceMembershipWakeProbe.swift --self-test
```

The simulated one-second window compares an immediate read and 20 ms polling with the same polling schedule plus at most one extra wake-driven read between polls. It covers timely, missed, delayed, and duplicate callbacks, other windows and codes, and missing or ambiguous membership. It also checks nil, short, and unaligned payloads. No SkyLight connection is opened for the self-test.

## Optional manual check

1. Use an isolated macOS 27 test login with two existing Spaces and a disposable window on one of them. Use the fixture's WindowServer ID (for an AppKit fixture, its `NSWindow.windowNumber`) and the other Space's raw managed Space ID from your test tooling, rather than its desktop number. The probe requires these IDs as inputs; it does not discover windows or Spaces.
2. In that login, from `v4`, run:

   ```sh
   swift -swift-version 6 Scripts/SpaceMembershipWakeProbe.swift \
     --live-disposable-session "$FIXTURE_WINDOW_ID" "$DESTINATION_SPACE_ID" 10
   ```

   The last argument is the observation duration in seconds (1–15). The option explicitly authorizes requesting notifications for the one fixture on this CLI's own WindowServer connection.
3. After `Ready`, manually move the fixture to the destination before the observation ends. For a separate control, leave the fixture in place and switch only the active Space. The probe does not launch windows, generate input, or perform either action.
4. Compare the first confirming read and read counts. Times are elapsed from the start of observation, sampled just before the read; the observer cannot measure time from your action or a submitted move. Read counts stop at first confirmation for each strategy; callback counts cover the observation. Zero callbacks after a confirmed move is a delivery miss **for that run and setup**. Successful registration and a successful watch request do not establish coverage.

The live comparison models the existing immediate read and 20 ms poll cadence on a shared time grid; it does not reproduce product task scheduling. A wake does not reset the next polling deadline. A synchronous private call or the OS scheduler can delay actual sampling, and the monitor can miss a membership change that reverses between reads. The live window is an observation interval, separate from the product's one-second membership timeout. The script prints only fixture-matching callback counts and comparison results, never window or Space IDs, event records, titles, or payloads. It clears its watch list and unregisters callbacks on normal exit. The one-shot process has a watchdog and does not leave any subscription running.

## Source and limits

- [AltTab's SkyLight declarations](https://github.com/lwouis/alt-tab-macos/blob/88e404ca37221a95e5f673a865eed5a96dd0df40/src/macos/api-wrappers/SkyLight.framework.swift#L140-L172) provide the connection registration and watch-list ABI. Its [callback](https://github.com/lwouis/alt-tab-macos/blob/88e404ca37221a95e5f673a865eed5a96dd0df40/src/events/WindowServerEvents.swift#L110-L127) and [membership routing](https://github.com/lwouis/alt-tab-macos/blob/88e404ca37221a95e5f673a865eed5a96dd0df40/src/events/WindowServerEvents.swift#L250-L274) show the window ID at byte offset 8. The probe reads only that field, synchronously and unaligned, after checking for at least 12 bytes. AltTab reports that a per-window request may be necessary for delivery and replaces the connection's watch list.
- [Glide's notifier teardown](https://github.com/tmandry/glide/blob/f7b6055e57d46dce701435be24010c366ed3968c/src/sys/window_server.rs#L615-L632) supplies the matching removal ABI. [JankyBorders' declarations](https://github.com/FelixKratz/JankyBorders/blob/a7297ca7d1933f3a30b12e8f10750e8d84eeee1e/src/misc/extern.h#L7-L11) and [CLI event pump](https://github.com/FelixKratz/JankyBorders/blob/a7297ca7d1933f3a30b12e8f10750e8d84eeee1e/src/main.c#L152-L159) show how to drain the CLI connection's event queue and [set up its run loop source](https://github.com/FelixKratz/JankyBorders/blob/a7297ca7d1933f3a30b12e8f10750e8d84eeee1e/src/main.c#L202-L225).
- Keyboard Cowboy's [membership reader](../Components/Spaces/Sources/Spaces%2BSnapshot.swift#L90-L106) and [verifier](../Components/Spaces/Sources/Spaces%2BNavigator.swift#L119-L128) supply the query and success condition. The separate active-Space arrival verifier is outside this experiment.

The source describes private APIs whose payload and delivery can change across macOS builds. Symbol presence was checked on macOS 27.3.1; live registration, payloads, delivery, and teardown were not exercised.
