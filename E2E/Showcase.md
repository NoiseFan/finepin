# Finepin pin examples

Run `bash scripts/render-pin-showcase.sh` from the repository root. The default output is `.build/pin-showcase`.

The fixture draws a mountain lake at sunset and twilight using Core Graphics. It places Finepin’s own AppKit buttons, hover controls and toolbars on independent offscreen bitmaps. These are synthetic layout examples. They contain no desktop screenshots or recorded frames.

| Scene | What to check | Preview (click to enlarge) |
| --- | --- | --- |
| Region selection | The round pin sits outside the upper-right corner. The action bar leaves room for the image. | [<img src="pin-static.png" alt="Sunset selection with the standalone pin" width="320">](pin-static.png) |
| Pinned image | Close and Unpin sit above the two corners. The scale appears at the bottom. | [<img src="pin-hover.png" alt="Hover controls on a sunset lake" width="320">](pin-hover.png) |
| Editing a pin | Pin Again sits immediately left of Undo. Output controls remain below the image. | [<img src="pin-editor.png" alt="Editor actions for a pinned image" width="320">](pin-editor.png) |
| Live selection | The notice explains which annotations remain when pinning a live region directly. | [<img src="pin-live-selection.png" alt="Live pin notice above the lake" width="320">](pin-live-selection.png) |
| Later frame | Twilight replaces the sunset in the same crop. The control positions stay fixed. | [<img src="pin-live-frame.png" alt="Twilight lake with a crescent moon and cabin lights" width="320">](pin-live-frame.png) |
