# Display refresh-rate tools (for browserbench runs)

MotionMark is compared across browsers at 60 Hz (MotionMark's own advice). The built-in XDR display of this Mac runs at
120 Hz. These three tiny CoreGraphics / CoreVideo programs switch it for the current login session only and prove the
switch with a frame count. Nothing is written to disk; a logout or `sethz 120` restores 120 Hz.

```bash
d=/tmp/aere-hz && mkdir -p $d
for f in modes sethz vsync; do swiftc -O tools/bench/display/$f.swift -o $d/$f; done
$d/modes        # current mode + every mode with the same size (2026-12-07: mode 54 = 120 Hz, mode 55 = 60 Hz)
$d/sethz 60     # CGConfigureDisplayWithDisplayMode(…, .forSession); prints "result 0; now 1728x1117 at 60.0 Hz (mode 55)"
$d/vsync        # CVDisplayLink callbacks for 2 s; at 60 Hz: "callbacks/s 60.0  actual 60.00 Hz  nominal 60.00 Hz"
$d/sethz 120    # ALWAYS restore afterwards, also when the run fails (chain it after the run with `;`)
```

Verified 2026-12-07 both ways (60.0 and 120.0 callbacks/s). `browserbench.py --expect-fps 60` additionally marks a
run INVALID when the page's measured requestAnimationFrame rate is more than 3 Hz from 60.
