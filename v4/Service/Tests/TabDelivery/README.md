# Physical Tab delivery acceptance

Build from `v4` with Xcode/Swift 6.3+ and Python 3. Building neither opens an app nor requests access:

```sh
out=$(bash Service/Tests/TabDelivery/build.sh)
```

This stages current working sources in a fresh temporary tree, builds the release Service there, and signs two separate app bundles (ad hoc by default; set `SIGNING_IDENTITY` for a certificate). Only the staged Service changes: the bundle ID is distinct, the eligible frontmost target must be the witness, and Spotlight/Rex preflight and launches are replaced at the action boundary. Those actions can **only write markers**. Real Service startup, the menu opt-in, CGEvent tap, dispatch queue and PID-targeted replay are used. This tests dispatch, not Launch Services or the appearance of either production app.

## Offline GUI fixture

Use a disposable macOS guest with a directly attached/passed-through **USB keyboard**, or a dedicated test Mac with a clean local login. A remote desktop or virtualization frontend forwarding host key events is not a physical HID witness. Match the build machine architecture and macOS deployment target. Snapshot the guest before provisioning. Do not copy in user preferences, configurations or workflows. No production Service, v3, remapper, terminal Secure Keyboard Entry, or other app with input hooks should be running. The Service's IPC endpoint and mapping stores are per-user, even though the bundle ID differs.

Copy `Service.app`, `Witness.app` (preserve signatures, e.g. with `ditto`), and `check.py` into one directory in the guest. Disconnect networking. In Terminal inside **that guest only**, change to that directory. Grant only the copied `Service.app` Accessibility and Input Monitoring. Leave all keys released and Caps Lock off.

```sh
codesign --verify --strict Service.app && codesign --verify --strict Witness.app
: >service.log
: >witness.log
open --stderr "$PWD/service.log" ./Service.app --args --enable-modifier-remaps -workflowsEnabled NO
```

In the Service menu select **Enable Supervised Tab+D/E Preset for This Launch**, confirm **Tab hold is active**, then close the menu. No normal app needs to be installed as the Spotlight or Rex destination.

```sh
open -W --stderr "$PWD/witness.log" ./Witness.app
python3 check.py .
```

Click the witness window once. Use the **physical ANSI key positions**, one gesture at a time:

1. Tap and release D, then E, then Tab alone.
2. Hold Tab, press and release D, then release Tab. Pause a second.
3. Hold Tab, press and release E, then release Tab. Pause a second.
4. Tap and release E, then D. Click **Finish** with the mouse.

The checker requires ordinary D/E pairs bracketing the chords, exactly one Service-tagged Tab pair, no extra Tab/D/E edges, uninterrupted key-window focus during the measured sequence, and exactly the ordered D and E sink markers. If nothing works, a blank log cannot pass. On failure retain the two logs, build revision/diff, macOS version and keyboard model. Quit the test Service via its menu and discard the guest snapshot.

The Service's `0x4B435634` event-source tag intentionally bypasses its event router; posting test input with that tag cannot exercise physical ingress. An untagged CGEvent is still software input, with potentially different source PID, delivery point, target and HID key-state behavior. The witness reads the tag on **output** to distinguish replay from a leaked native Tab. It has no global monitor, event injector, key logger outside its own window, or input permission requirement.
