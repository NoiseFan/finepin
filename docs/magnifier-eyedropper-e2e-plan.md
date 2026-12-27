# Finepin magnifier and color sampling E2E plan

These cases are the minimum desktop plan for the unified selection session. They require a signed Finepin build and a real screen-capture permission grant. The current implementation can run the offline boundary tests, but the system capture entry does not expose the unified selection session yet.

| ID | Scenario | Evidence | Current state |
| --- | --- | --- | --- |
| M01 | Pointer over a known sRGB pixel | Crosshair center and copied `#RRGGBB` match the frozen source pixel | Offline boundary test ready, desktop blocked |
| M02 | Pointer at each screen corner | Magnifier stays within the display and keeps the sampled pixel centered | Offline placement test ready, desktop blocked |
| M03 | Sampling before a region exists | HEX label is visible and `C` copies uppercase `#RRGGBB` then closes the session | Planned for unified session |
| M04 | Sampling while dragging | `C` closes the session without producing a screenshot or changing the old clipboard on an invalid sample | Planned for unified session |
| M05 | Confirmed region | Magnifier and color hint disappear while the confirmed region remains unchanged | Planned for unified session |
| M06 | Zoom keys | `+`/`=` reach 11, `-` reaches 26, and the crosshair and HEX value stay stable | Offline zoom test ready, desktop blocked |
| M07 | Selection overlap and screen edge | Placement avoids the selection when possible, otherwise uses the visible intersection without changing the source pixel | Offline placement test ready, desktop blocked |
| M08 | Frozen source isolation | Overlay, cursor, toolbar, and magnifier pixels do not affect sampled output | Requires real unified session |

## Local evidence

Run `scripts/test-magnifier.sh` for the four offline boundary cases. This checks zoom limits, sRGB conversion, fractional source coordinates, and edge placement. It is not a desktop or permission test.

## Desktop blockers

The current machine reports false for both Accessibility and Screen Recording preflight checks. The existing region entry also launches `/usr/sbin/screencapture` directly, so these E2E cases cannot be claimed as passed until a unified Finepin selection session is available and a real desktop run has been granted the required permissions.
