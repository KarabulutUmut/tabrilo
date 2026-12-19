# Tabrilo UI system

The historical Windows 0.2.8 readability build and native Mac glass remain the approved visual references for source builds.
Preserve caption surfaces, highlights, type, blur, wheel geometry, speed and gestures. STATUS.md separates appearance from functional checks.
Product name: **Tabrilo**. Tagline: **Your files. Ready to share.**

## Visual identity

Calm, compact, capable desktop utility. Avoid an enterprise dashboard, decorative clutter, and reference-app imitation.
Original logo direction: a folded paper ribbon forming a subtle T, legible inside a rounded-square application badge.
Create original editable vector artwork and generated Windows icon/Mac icon assets with a simple reproducible export path.
Create a simplified monochrome tray/menu-bar mark. Do not reuse third-party app artwork or bundle proprietary font files.
Name/repository selection is not a trademark-clearance claim.

## Color tokens

| Token | Light | Dark |
| --- | --- | --- |
| Background | #F7F8FA | #111820 |
| Surface | #FFFFFF | #1A2430 |
| Primary text | #18212F | #F2F6FA |
| Accent | #0F766E | #5EEAD4 |
| Text on accent | #FFFFFF | #111820 |
| Secondary text | #566170 | #B4C0CE |
| Error/destructive | #B42318 | #FDA29B |

Define borders, hover, pressed, disabled, selection, and keyboard focus as derived/explicit tokens.
Validate actual text/control contrast in both themes; these tokens are not an accessibility certification.
Use color with text/icons, never color alone for success, warning, destructive actions, or selection.
The Mac wheel uses one masked NSVisualEffectView with popover material and behind-window blending on macOS 15 and later.
The disk and sector tints and material opacity come from shared tokens. The drag rejection panels keep their own opacity.
Compare the held Finder and keyboard wheels over the same detailed, light and dark surfaces. Record effective treatment with captures.
The tested macOS 26 NSGlassEffectView drew a faceted outer edge on the transparent panel. The masked material preserves the circular rim.
Reduce Transparency or increased contrast selects an opaque disk.
A graphite or light rim encloses neutral sectors. A heavier outline and teal selection identify the active command.
Keyboard invocation briefly settles the foreground unless Reduce Motion is on. The Finder rejection scrim owns cancellation across screens.
Each sector shows an original 24-unit vector and a short label. Accessibility exposes the full semantic command name.
The light, dark and wheel dictionaries in shared/design/tokens.json contain colors. Material metrics live under material.
wheel-icons.json supplies the platform-independent strokes. Opaque document canvases preserve the file's own colors.
WPF uses the shared geometry, strokes and labels. A clipped display-only HWND hosts a native composition island with DesktopAcrylicController.
The acrylic island attaches before the first visible frame, after input shields are ready.
Native tint and luminosity allow background color through the center and sectors. Selection and labels remain separate WPF artwork.
On glass, a compact theme-colored surface behind each caption keeps its text and icon sharp over light or dark content.
The center uses the same treatment. The sector and disk opacities stay unchanged. Settings reports the last material decision. Check composed desktop pixels and actual held-file gestures for acceptance.
The WPF OLE wheel owns input. High contrast, reduced transparency, unavailable composition and a refused backdrop use the solid palette.
The app carries the Windows App SDK composition runtime and supports this material path on Windows 10.
System appearance is the default; users can select Light or Dark.

## Typography and geometry

Use native system fonts: Segoe UI on Windows and the system font on macOS; no external font installation required.
Keep comparable hierarchy and density rather than demanding identical glyph rendering across operating systems.
Initial scale: 13-14 logical-unit body, 12 secondary labels, 20-24 page headings, 16 section headings.
Use an 8-unit spacing rhythm with 4-unit fine spacing, 8-12-unit control corners, and consistent icon sizing.
Controls should have comfortable pointer targets; respect text scaling and platform accessibility preferences.
Use original coherent line icons with visible labels/tooltips; do not replace core actions with ambiguous icons alone.
Native title bars, minimize/maximize/close behavior, file pickers, and permission dialogs remain platform-native.

## Application structure

Home, Recent results, and Settings form the primary navigation.
Home has a drop/paste target, selected files with removal controls, contextual action groups, and restrained recent results.
Do not create empty analytics cards, marketing banners, dummy statistics, or unnecessary sidebars.
The selected file list supports multi-select, clear filenames/types, unsupported reasons, and removing items without deleting originals.
Recent results show outputs, operation labels, missing-file states, open/reveal actions, and clear/disable controls.
Do not store unredacted previews in history. Keep the history limit at 50 references.
Settings groups: Appearance, Shortcuts/Wheel, Files/Exports, Privacy/History, Startup/Tray, Updates/About.
Integration shows “Word & PowerPoint conversion” with “Included, works offline”. Components identifies the renderer and links to notices.
Only offer controls that actually affect behavior; an unimplemented preference is not a functioning feature.

## Editors

Shared layout: contextual title/selected files, primary preview canvas, operation controls, bottom Cancel and Export actions.
Use a responsive layout and sensible minimum sizes; controls must remain reachable without fixed-position clipping.
Provide zoom-to-fit/actual-size where useful, keyboard navigation, and clear original/result comparison.
Image edit/crop/annotation/frame/redaction share a consistent canvas model and undo/redo patterns.
Draw, move and resize crop and mask regions on the canvas. Numeric fields provide precision.
Draw actual annotations in the editing view and use handles and outlines for selection.
Keep the result view separate from the editing canvas and process current edits for Copy and Save.
PDF organization uses a page-thumbnail grid with multi-select, order, rotation, duplication, removal, and insertion.
Long documents use virtualization/bounded thumbnails, not eager full-document rendering.
Show source/output formats, destination, naming, dimensions, quality, and estimated/actual size where meaningful.
Do not display fabricated compression percentages or progress. Recalculate results after option changes where feasible.

## Radial action wheel

Tap Shift, Control or Alt/Option during a file drag to choose Convert, Tools or Actions. Change modes in place.
Anchor the graphite wheel near invocation within the monitor work area. The shared diameter is 328 logical units.
The top slice is index zero. Angles increase clockwise. Match the visible sectors exactly when hit testing.
Convert shows the supported formats directly. Tools reflects the full selection and Actions keeps six fixed positions.
The center and gaps are neutral. Once acquired, release outside a slice cancels even over a valid folder.
An outside release leaves the source in place and the receiving folder untouched.
Returning while still holding the button is valid. Releasing a modifier never commits a drop. Escape latches cancellation.
During a Windows drag, recognize a solo Alt tap on release so Alt+Tab can switch windows without opening the wheel.
Keyboard mode exposes labeled actions, mode switching, focus navigation and Enter.
Keep progress and completion on the invocation monitor, including negative desktop coordinates. Jobs opens on request.
For Move, offer Cancel for files. For a folder, distinguish Stop queued items from Cancel in the active Windows transfer dialog.
Open the editor only when the action needs selection, configuration, or preview.
Wheel navigation supports arrows, Tab, Enter, and Escape. Label all actions for accessibility.
Test edge positioning, multi-monitor coordinates, mixed DPI, focus restoration, interrupted drags, and repeat invocations.
Native drag-and-drop payload acquisition is required; no clipboard polling, process injection, or fake inside-only global behavior.

## Shortcut model

Bindings refer to semantic command IDs with explicit app/editor/global scopes.
Use Ctrl on Windows and Command on macOS for equivalent primary commands; users may customize supported bindings.
Initial suggestions: Open Ctrl/Cmd+O; Paste Ctrl/Cmd+V; Undo Ctrl/Cmd+Z; Home Ctrl/Cmd+1; Recent Ctrl/Cmd+2.
Use a consistent app-scoped wheel command and display the actual configured binding; do not silently steal OS-reserved shortcuts.
Detect conflicts and explain unavailable global keys. Normal text editing takes precedence while editing a text field.
Publish platform-default bindings from shared command data rather than maintaining inconsistent manual lists.

## Privacy-first workflows

Annotate and Redact have different labels, controls, and explanatory text.
Redact uses opaque solid masks and defaults to fresh PNG export; no blur or pixelation modes under the Redact name.
Show a short factual note: the exported copy is processed, while the original and backups remain unchanged.
Copy Result copies only the processed image. Sharing does not require an intermediate cloud upload.
Share copy combines user-selected edits, metadata removal, and optional resize/compression with explicit results.
Metadata UI uses File information and Remove personal metadata; explain supported fields rather than promising anonymity.
PDF metadata UI explains that comments, attachments, hidden content, and page redaction are different operations.

## QR results

Show payload text, type if recognized, source/page, and a location/preview when feasible.
Make multiple results easy to select/copy. A URL's real destination must remain visible before Open.
No automatic navigation, link preview network request, executable scheme, or clipboard replacement.
No-code-found, unsupported input, and cancelled scan are distinct outcomes.

## Jobs, errors, and updates

Keep long operations off the UI thread. Allow cancellation and show which inputs succeeded or failed.
Use determinate progress only when measurable; otherwise a labeled busy state with cancellation.
Export succeeds only after the output exists and validates; show its real location with Open/Reveal actions.
Keep job outcomes available from Jobs and show compact feedback near the user’s work. Preserve errors and partial results until dismissal.
Provide concise actionable errors and optional sanitized technical detail, not raw stack traces in primary UI.
Local builds have no configured update channel. Preserve the inactive state and the existing About and version treatment.
Keep consent, busy handling and signature failure feedback for isolated updater tests. Source updates happen outside the app.
Make tray behavior visible. Launch at login is opt-in. Distinguish closing Home from Quit.

## Accessibility and visual verification

Support keyboard-only operation, screen-reader labels, visible focus, reduced motion, system scale, and high-contrast needs.
WPF reads Windows text scale and uses system colors in high contrast. Keep wheel focus and selected sectors visible in each mode.
Do not rely on hover-only actions or color alone. Animate briefly and respect reduced-motion settings.
Check both light/dark themes, empty/loading/error states, long filenames, narrow windows, and 100/125/150/200% scale.
Review screenshots from the actual native Windows app; source layouts or mock images are not runtime evidence.
On the MacBook, check Finder, Control/Option switching, keyboard focus, accessibility roles and actual packaged window captures.
VoiceOver execution is owner-deferred. Record physical display and system-setting coverage separately from appearance overrides.
