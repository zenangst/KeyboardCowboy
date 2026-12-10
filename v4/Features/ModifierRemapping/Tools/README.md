# Quote → Keypad physical smoke

Use the already-running opt-in v4 build with the Quote → Keypad layer and Escape tap / Left Control hold enabled. The witness needs no separate input permissions. It opens a disposable window and reports downstream keycodes, event types, repeat bits and flags for the current prompt. It records no characters, does not watch other windows, and posts no events.

From `v4`, run one binding at a time. Supply the actual **decimal ANSI virtual keycode** and expected keypad digit from the build. For example, if J (38) maps to keypad 1:

```sh
sh Features/ModifierRemapping/Tools/run-tap-hold-probe.sh --quote-keypad 38 1
```

Follow the prompts in the witness window:

1. Tap Quote: one Quote down/up pair.
2. Hold Quote, press the mapped letter, release Quote first, then keep the letter held until it repeats. Expect the specified keypad down, one or more repeats, and one up, all with the Numeric Pad flag.
3. Tap Escape: one Escape down/up pair. Then hold Escape, use the layer, and release Escape: expect Control down/up surrounding a keypad pair with both the Control and Numeric Pad flags.
4. Hold Quote until the prompt advances, then release it and tap the letter alone. Expect no Quote or keypad edges and an unmodified letter pair.
5. Hold Quote and the letter, click the second disposable window with the mouse, release both keys there, and click back. Expect an unmodified letter pair followed by a fresh keypad pair. This confirms behavior after returning to focus; the witness cannot see the release delivered to the other window.

Each input step has a 20-second timeout. A mismatch, timeout, or unexpected focus loss fails the run; terminal output includes the observed edges. Repeat the run for other configured bindings. If the system’s key repeat is off, the repeat step cannot pass.

For a check without opening a window:

```sh
swift build --package-path Features/ModifierRemapping -c release --product ModifierFlagsProbe
Features/ModifierRemapping/.build/release/ModifierFlagsProbe --quote-keypad-self-test
```

## Native Tab / Fn hardware witness

Run on a keyboard with physical Tab, Fn/Globe and an F1-position key, with no remapper intercepting those keys. Use the current keyboard settings; no input permissions are needed.

```sh
sh Features/ModifierRemapping/Tools/run-tap-hold-probe.sh --tab-fn
```

Click the witness window, follow each prompt once, release all keys, and click **Next** with the mouse. Keep the window focused. Finish each step within 20 seconds, even if a key seems to do nothing.

1. Tap physical Tab. Check the delivered event types and flags on both edges.
2. Press and release physical Fn/Globe alone. Check whether it delivers `flagsChanged` edges and whether the Fn flag changes.
3. Tap ANSI A alone, then repeat in the next step with Fn held through A's release. Compare A's down/up types and flags across the two steps.
4. Tap the physical F1-position key alone, then repeat in the next step with Fn held through its release. Compare any delivered F1 down/up types and flags. Depending on the keyboard and settings, one or both presses may invoke a system action instead of delivering F1.

The report shows keycodes, AppKit event types, repeat bits, raw flags (from the backing CGEvent when available), and whether the Fn flag was set. It includes only the keys allowlisted for each prompt (up to 32 events each), reads no characters, and passes events through. A completed run isn't a parity verdict. An empty step means only that none of its allowlisted events reached the focused window; this does not measure HID ingress or system/media events.

After building as above, check the allowlist and sample cap without opening a window:

```sh
Features/ModifierRemapping/.build/release/ModifierFlagsProbe --tab-fn-self-test
```
