# Tabrilo review status

The owner accepted Windows 0.2.0 at [c3f3cb9](https://github.com/KarabulutUmut/tabrilo/blob/c3f3cb9a20421528fe5b4ef40592a8d7ebc1d147/STATUS.md).
The [previous Mac handoff](https://github.com/KarabulutUmut/tabrilo/blob/fd7c76d6d9d560dad9ee5d7535c0f7cbc4229383/STATUS.md) records the 0.2.0 packages from
`da3a9ff8fd6d6524ebd04d80521dc09f49c3c519`, build 1795886827. Its reviewed head changed only STATUS.md.
[Draft PR #9](https://github.com/KarabulutUmut/tabrilo/pull/9) contains the Mac glass candidate for owner review.

## Mac review packages

Both editions use executable source `98fa15692648b08b6215d561fcef1ae4d70d4fea`, version 0.2.1, build 1796072638.
They are arm64, target macOS 15.0, use ad-hoc signatures and have an unconfigured production feed.
In the commands below, set `R=98fa15692648b08b6215d561fcef1ae4d70d4fea`, `P="$PWD/artifacts/package/macos/$R"` and
`V="$PWD/artifacts/verification/macos/$R"` in the checkout. Each edition contains its app, ZIP, inventory, symlink list and review receipt.

| Edition | ZIP bytes | Installed file bytes | ZIP SHA-256 |
| --- | ---: | ---: | --- |
| Core | 5,599,808 | 14,871,338 | `f031856978fcc519687ac22f62ad8a964b5b2a82bfee9e1ecff593a2ac390c07` |
| Office | 330,404,766 | 820,772,358 | `3c484ed0fc11bf88d5217762787f966a3a19c94dbe58fccf34cbf5f7528caa1b` |

`sh apps/macos/package.sh core` and `sh apps/macos/package.sh office` exited 0. Logs are in `artifacts/macos/98fa156-{core,office}-package.log`.
Launch with `open "$P/core/Tabrilo.app"` or `open "$P/office/Tabrilo.app"`. Quit the running edition before switching.
Hardware was Mac15,3, Apple M3, native arm64, macOS 26.6.2 (25G83), Swift 6.4.2, SDK 27.2 and built-in Retina at 1512 × 982 points, 2×.

## Native results verified with evidence

| Area | Executed checks and local evidence |
| --- | --- |
| Wheel and shell | Nine composited captures across Convert, Tools and Actions on light, dark and textured backdrops. Inspected solid fallback, native Home, Jobs, Recent, Settings, Float and feedback. `$V/{wheel-review,interface-review}.png`, `$V/core-desktop/`. |
| Finder | Native Finder held a real file over a receiving folder. Outside, center, gap, Escape, edge, leave/return and valid release passed with Home open and closed. Verified source hash and destination contents, Finder paste and Float drag-out. `artifacts/macos-finder/run.YJ1VosSJ/`. |
| File actions | A single Copy Path press published both Unicode paths in order. AppKit returned AX error −25200 for the press. The clipboard generation and exact payload verified it executed. Native Share cancellation and Terminal shell cwd passed. `artifacts/macos/actions/run.5DPPavAW/actions.json`. |
| Shortcuts and editions | Tested migration, conflict/reserved bindings, configured menu dispatch, text Undo/Redo, three keyboard wheel modes and restore defaults. Two separately installed editions refused a second gesture owner and transferred ownership after quit. |
| Jobs | A mixed batch kept the successful output, reported its failed item and retried only the corrected item. Cancellation completed in 18.82 ms in the separate batch exercise. `$V/core-desktop/desktop.json`. |
| Editors | Six native image flows and external paste passed. An independent decoder matched 1,600 redacted and 6,400 preserved pixels. Stale saves rolled back. The PDF board exported six independently checked pages in order 1, 3, 2, 5, 4, 6. `$V/core-editor/{receipt,independent}.json`. |
| Processing | Freshly extracted packages with system-only PATH passed image, PDF and QR self-checks. Independent readers checked written media. Packaged archive readers decoded ZIP, TAR, GZIP, TGZ and RAR. Cross-volume Move, archive guards and cancellation passed. |
| Offline Office | Bundled Office and Core with a selected user-folder engine preserved passive HTTP(S) links and page fields. Compared PDF text/annotations and eight PNG/JPEG pages per edition. Zero connections observed to instrumented targets. Remote resources, unsafe fields and invalid engines were rejected. |
| Installed updates | Actual Core→Core and Office→Office consent, installed replacement and relaunch passed. Both retained state and exports. Core rejected a tampered archive and a wrong-edition offer. Post-update Office reproduced all eight reference images pixel for pixel. |
| Permissions | Integration refreshes actual Accessibility and Input Monitoring state. The interactive package reported both available. Owner declined a grant/revoke rehearsal and kept VoiceOver off. The granted-before-update case remains unverified. |

One masked AppKit behind-window material provides the glass on macOS 15 and later. The macOS 26 glass view produced a polygonal edge on this panel.
The wheel keeps its original hit geometry and acquired-drag shields. Reduced transparency and increased contrast select the solid fallback.
MacBook captures cover light/dark, increased contrast and an app-local larger-text override. System motion and transparency settings stayed unchanged.
Physical macOS 15 visual acceptance and mixed-scale, multi-display dragging remain unverified.

## Performance and reproduction

Finder timing started at the scripted modifier event during a native drag. WindowServer reported the acquired panel and shield at 304.1 ms.
The first captured frame was available at 433.4 ms including capture I/O. During a separate batch, route dispatch took 0.61–3.14 ms and the captured frame took
109.58 ms. These are software observations. Idle CPU was 0.037 CPU seconds over 1.006 seconds. Resident memory spanned 98,369,536 to 161,284,096 bytes
from the start to the end of the desktop exercise. See `desktop.json` and the Finder log above.

Run from the checkout. The following commands exited 0. Synthetic clipboard replacement was authorized in this review.

- `"$P/core/Tabrilo.app/Contents/MacOS/Tabrilo" --desktop-check "$PWD/tests/fixtures/navigation.pdf" "$V/core-desktop"` exercised the native window controls.
  Editor, clipboard receiver and decoder commands are recorded in `$V/core-editor/receipt.json`. Use a fresh evidence directory when repeating.
- `sh apps/macos/test-finder.sh "$P/core/Tabrilo.app" --replace-test-clipboard` and `sh apps/macos/test-actions.sh "$P/core/Tabrilo.app" --replace-test-clipboard`.
- `sh apps/macos/test-file-operations.sh --cross-volume`. See `artifacts/macos/98fa156-files.log` and `artifacts/macos-archive-tests/$R/packaged-{core,office}.json`.
- Extracted media receipts are in `$V/{core,office}-media/`. Exact Office commands, results, PDF targets and independent raster measurements are in
  `$V/{core,office}-links/`. The selected Core engine path is in `artifacts/macos/selected-engine-glass/engine-path.txt`.
- `sh apps/macos/test-edition-switch.sh "$P/core" "$P/office"`. See `artifacts/macos/edition-switch/D066406A-F080-414B-AEA9-734EDD9CC9D6/result.json`.
- `sh apps/macos/rehearse-update.sh "$P/core/Tabrilo.app" accept` and the same command with `"$P/office/Tabrilo.app"`. Core also ran `tampered` and `wrong-edition`.
  `$V/review-packages.json` indexes all four logs and receipts. Both isolated identities reported denied permissions before and after the accepted updates.
  Post-update Office decoding is in `artifacts/macos/rehearsals/a5ae83df-1fc4-4949-adb7-9e49363422f7/independent-after.json`.
- `sh apps/macos/check-dependency-versions.sh`, `scripts/check-manifests.ps1`, `scripts/check-docs.ps1 -SelfTest` and `git diff --check origin/main...HEAD`.
  Run the PowerShell scripts with `.tools/pwsh-7.7.0/pwsh -NoLogo -NoProfile -File`.
- The executable revision passed [hosted arm64 macOS 15.8.2](https://github.com/KarabulutUmut/tabrilo/actions/runs/46512807670),
  [Windows processing](https://github.com/KarabulutUmut/tabrilo/actions/runs/46512807542) and [C# CodeQL](https://github.com/KarabulutUmut/tabrilo/actions/runs/46512807485).
  The PR Mac job exercises Core. Office package and desktop evidence above comes from this MacBook. The Windows preflight tests run on PRs. Installed Office rendering
  runs in the separate [Windows installer workflow](https://github.com/KarabulutUmut/tabrilo/actions/runs/46512689725). Current handoff checks are attached to the PR.

## Next actions

1. Review the two packages, actual screen captures and draft PR. The owner checklist lives in `~/Developer/Tabrilo-Owner-Guide.md`.
2. Verify mixed-scale dragging and physical macOS 15 visuals when suitable displays and hardware are available.
3. Implement and visually accept the separate WPF glass pass on Windows against the shared design.
4. Before public distribution, approve a publisher route and source/material delivery, configure production feed trust, test each installed edition and authorize publication.
