# Finepin screenshot toolbar minimum acceptance plan

This PR delivers the toolbar view, state updates, and the SVG resource chain. Screenshot sessions, selection, window enumeration, magnifier, editor handoff, and real desktop permissions remain outside this PR.

## Local checks

- `scripts/build.sh` copies `Resources/icon/*.svg` into `Finepin.app/Contents/Resources/icon/`.
- `scripts/check.sh` checks the bundle ID, signature, localized resources, and at least 20 non-empty SVG files.
- `ShotToolbarLayout.size` returns enough space for every button and divider.
- `ShotToolbar.update(state:)` changes selected and enabled states only. It does not trigger a screenshot action.
- SVG files contain no other product name or user-visible brand text. The non-user-visible group identifier in `Pin.svg` uses a neutral name.

## Future real desktop E2E

Run these scenarios from the Finepin region screenshot entry after the screenshot session owns the toolbar. None are claimed as passing in this PR.

1. After a non-empty selection is confirmed, the complete toolbar stays within the screen's usable area and every button is discoverable through its accessibility name.
2. Selecting an annotation tool uses the accent color only for the selected tool. Undo and redo availability follows the session history.
3. A failed save leaves the toolbar visible. Cancel closes the overlay and clears the session.
4. Copy, save, save as, open in editor, and scrolling capture are each handled by the host session. The produced image excludes the toolbar.
5. When Accessibility or Screen Recording permission is unavailable, record the block and stop. A local build or layout check is not a desktop acceptance result.
