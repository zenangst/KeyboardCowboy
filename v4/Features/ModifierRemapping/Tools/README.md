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
