# Native Tab / Fn hardware witness

### What the v3 remap presets reproduce

`modifier-remaps.json` can hold both the Escape → Left Control `mapping` and a Tab → Fn `workflowHold`. With Remapping enabled, the Service watches this file. Without an enabled Tab rule it leaves physical Tab alone. With the rule enabled, workflows match the transformed event; unmatched chords pass through.

The presets contain v3's exact source flags: non-coalesced alone or with one sided Shift, Option or Command; Escape also accepts Fn, and Tab also accepts one sided Control. Both declare a 125 ms tap and 75 ms hold. The v3 controller decorated chord keys immediately, scheduled standalone modifier output at **tap minus 10 ms** (115 ms by default), and tested for a tap at **or before 125 ms**. It did not wait 75 ms to begin a chord. In v4, a foreign release never emits a tap, a committed Control hold never also taps, and a swallowed chord keeps its repeat/up paired with its down.

Tab hold transforms keyboard events in the session tap before workflow matching. Unconsumed events continue downstream with the transformed keycode and flags. The hold sends Fn `flagsChanged`; a native Fn press can take over the release. All 31 legacy virtual-key translations are one-step replacements, and Numeric Pad is added based on the output. For actual keyboard events `96 → 0` and `71 → 0` mean ANSI A, not Power/Eject. Subtype-8 auxiliary brightness, volume, mute, keyboard illumination, play, previous and next controls use their own NX IDs. Unknown system-defined events pass unchanged. Firmware-only inputs and events reserved upstream of the session tap are not observable; a synthetic Fn flag does not change the keyboard's firmware mode.

### Before a physical trial

Use a user-authorized disposable macOS account or VM. The Service's `--configuration`
override selects a workflow file; it does not isolate remap files, preferences, or
permissions. Keep only one remapper active. The standalone tap/hold probe
(`--escape` or no arguments) installs its own tap and needs Input Monitoring and
Accessibility; stop the Service and any other remapper before using it.

### Quote-to-Keypad trial limitation

Older trial notes refer to `--quote-keypad <letter-keycode> <digit>`. Neither the
wrapper nor the probe implements that mode. `--tab-fn` observes only Tab, Fn,
ANSI A and F1, and `--escape` checks a standalone Escape rule. Neither is a
substitute for testing the Service's Quote layer.

For a partial check in an authorized disposable trial, use the passive
[Keyboard Fixture](../../../Service/SMOKE_TESTS.md#app-scoped-leader-key) with the
trial Service as the only remapper. Its focused window can show keypad down,
repeat and up events, including when Quote is released first. It does not log
Numeric Pad or modifier flags and cannot see releases delivered elsewhere. Do
not count this as a full Quote-layer pass.

### Tab / Fn physical witness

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
