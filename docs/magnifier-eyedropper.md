# Finepin magnifier and color sampling

This document defines the small boundary that the region-selection session will use for magnification and color copying. It does not change the screenshot entry, window selection, remembered selection, annotation, or toolbar flows.

## Frozen bitmap contract

The magnifier reads one frozen display bitmap captured when the screenshot session starts. It never samples the live desktop, overlay, selection border, cursor, toolbar, or magnifier view. The caller owns the bitmap lifetime and decides which display is active while the pointer moves.

`FinepinPixelSampler` maps a point in the display canvas to a fractional source-pixel position. The fractional position is retained for redraws so the grid follows sub-pixel pointer movement. The sampled source pixel is converted to an uppercase sRGB `#RRGGBB` value. Fully transparent pixels have no color value.

## Magnifier geometry

- The content area is `120 × 120 pt`.
- The blue border is `2 pt`, making the outer frame `124 × 124 pt`.
- The four candidate frames sit 10 pt from the pointer in the order upper-left, upper-right, lower-right, lower-left.
- A complete candidate inside the display and outside the current selection wins. A complete candidate with the least selection overlap is the fallback. If no complete candidate fits, the largest visible intersection is used while retaining the original drawing origin.
- The placement calculation uses a 5 pt safety inset for the complete-candidate check.

`FinepinMagnifierZoom` starts at 18 pixels per row and clamps to 11...26. The source neighborhood remains odd-sized, so the sampled pixel stays under the crosshair. `+` and `=` are expected to step toward 11. `-` steps toward 26.

## Color-copy boundary

When a session has a valid sample, it can pass the uppercase `#RRGGBB` value to `FinepinColorCopy` and close the capture. The helper rejects any other format before touching the clipboard. An invalid sample leaves the clipboard and session untouched. The session decides when the shortcut is enabled and when the magnifier is hidden after a confirmed selection.

## Integration boundary

The current Finepin region entry still delegates selection to the system capture process. This PR intentionally leaves that entry unchanged. A future unified selection session can construct `FinepinMagnifierView` from its frozen bitmap and call `update(at:in:avoiding:zoom:)` from pointer events. That integration must preserve the session rules above and must not feed overlay pixels back into the sampler.
