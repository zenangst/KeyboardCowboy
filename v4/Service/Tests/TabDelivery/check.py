"""Check the two logs after the witness exits; no GUI or permissions required."""
from pathlib import Path
import sys


def check(service, witness):
    sinks = [line for line in service.splitlines() if line.startswith("SINK ")]
    if sinks != ["SINK D", "SINK E"]:
        raise ValueError(f"expected one D then one E dispatch; observed {sinks}")
    events = [line for line in witness.splitlines()
              if line.startswith(("EDGE ", "FOCUS ")) or line == "FINISH"]
    expected = ["FOCUS in"]
    for key, tag in [(2, "other"), (14, "other"), (48, "replay"), (14, "other"), (2, "other")]:
        expected.extend(f"EDGE {key} {edge} {tag}" for edge in ("down", "up"))
    expected.append("FINISH")
    # Setup can activate/deactivate the window. The measured interval begins
    # at its last focus-in before the first control edge.
    first = next((i for i, line in enumerate(events) if line.startswith("EDGE ")), len(events))
    measured = events[max(0, first - 1):]
    if measured not in (expected, expected + ["FOCUS out"]):
        raise ValueError(f"unexpected witness trace: {measured}")


if __name__ == "__main__":
    directory = Path(sys.argv[1])
    try:
        check((directory / "service.log").read_text(), (directory / "witness.log").read_text())
    except (ValueError, OSError) as error:
        sys.exit(f"FAIL: {error}")
    print("PASS: Tab replay, chord suppression, D/E dispatch and ordinary D/E delivery")
