# Tabrilo functional acceptance

The owner accepted Windows 0.2.0. The binaries came from `ff2c490391384158a15bdd1a9694541c8728a1bb`, reviewed head `13ff9e6`, merged at `c3f3cb9`.
Windows receipts and the Windows-only desktop, UI, codec, installer and installed update evidence remain in the
[accepted handoff](https://github.com/KarabulutUmut/tabrilo/blob/c3f3cb9a20421528fe5b4ef40592a8d7ebc1d147/STATUS.md).
Authenticated readback of archive alert #1 returned HTTP 200, `fixed` at 2026-11-28 15:31:36 UTC.
The owner deferred visual redesign until native Mac functionality is complete.

## Mac review packages

[Draft PR #9](https://github.com/KarabulutUmut/tabrilo/pull/9) targets the accepted main. The executable and both review archives use source `da3a9ff8fd6d6524ebd04d80521dc09f49c3c519`.
Both are version 0.2.0, Mac build 1795886827, channel `review`, arm64 and ad-hoc signed. The deployment target is macOS 15.0.
Package directories are relative to `artifacts/package/macos/da3a9ff8fd6d6524ebd04d80521dc09f49c3c519/`.

| Edition | ZIP bytes | Installed file bytes | ZIP SHA-256 |
| --- | ---: | ---: | --- |
| Core | 5,404,621 | 14,335,951 | `83eea085ab8ecac724c43d6e03894d952d2656c038a9ba25743a98f216ce8337` |
| Office | 330,209,581 | 820,236,971 | `355e7dc56ac493023d764acd75a982954738d70b66caf213beda0ed500f2b5e2` |

Each edition contains `Tabrilo.app`, its ZIP, `review.json`, `inventory.sha256` and `symlinks.txt`.
Each ZIP was extracted to a fresh location. Strict bundle signature, file hashes, symlinks and processing with a system-only PATH passed.
Hardware was Mac15,3, Apple M3, arm64, `sysctl.proc_translated=0`, macOS 26.6.2 (25G83), Swift 6.4.2, SDK 27.2, Xcode at /Applications/Xcode.app.
The built-in Retina display was 3024 × 1964 pixels, 1512 × 982 logical points at 2×. GitHub authentication used the existing owner credential.

## Native capability and evidence

| Area | Mac status |
| --- | --- |
| Routing and state | Verified with evidence. Native pick/drop/paste and keyboard routes share capability checks, adjacent collision-safe publication and per-item Jobs. Verified mixed results, bounded history, recovery, themes and background behavior. |
| Finder gesture | Verified with native Finder events, with Home open and closed. Tested outside, center, gap, Escape, edge clamp and leave/return. Checked mode switches, source hash, receiving contents and one adjacent JPEG. |
| File actions | Verified with evidence. Finder pasted real file/folder references and received a Float drag. Unicode multi-path Copy, explicit Share cancellation, and Terminal's actual shell working directory passed external checks. |
| Move | Verified with evidence. Same-volume and real cross-volume file/folder transfer, self/descendant rejection, collisions, original hash after cancellation, and verified published destination through source retirement. A changed destination yields an explicit partial result. |
| Image processing | Verified with evidence. Required still-image formats, WebP export, rotated TIFF, white JPEG matte, JPEG-preserving metadata copy, sanitized PNG and multi-frame rejection. Compression reports measured sizes or no reduction. |
| Image editors | Verified Edit, Crop, Annotate, Frame, Redact and Share copy saves. A separate AppKit paste matched all 8,000 expected pixels. After an empty mask, its validation message can linger while editing a valid mask. |
| PDF | Verified full metadata rewrite, conservative/lossy compression, split/merge/organize, DPI scaling, rotated crop and annotation appearances. Independent readers checked text, geometry, links, outlines and pixels. Unsafe or unsupported operations give specific errors. |
| QR | Verified with evidence. Local Vision scan preserves multiple Unicode payloads, page and position. HTTP(S) opening requires confirmation. The results and Copy action are local. |
| Archives | Verified with evidence. Stored/DEFLATE ZIP, TAR, single-member GZIP, TGZ and a real single-volume RAR5 fixture. Descriptor-relative staging and bounded streamed output exercised rejection, cancellation, namespace changes and rollback. |
| Offline Office | Verified bundled DOCX/PPTX to PDF, PNG and JPG. Checked page two, tables, images, geometry and engine cancellation. External hyperlinks, active content and unsupported parts are rejected. Core reported its missing engine. |
| Installed updates | Verified actual Core→Core and Office→Office replacement, separate consent, relaunch, retained state and post-update Office rendering. Tested rejection, cancellation and retry, separate edition switch, and removal preserving exports. |
| Accessibility and hardware | Verified keyboard wheel, Retina edge, AppKit light/dark/high-contrast. Owner kept VoiceOver off. Mixed-scale displays, live TCC revocation, larger text and system-wide reduced-motion/transparency settings remain unverified. |
| Public release | Blocked pending separate signing, notarization, source/material delivery and publisher decisions. Review builds show the production feed as unconfigured. Editable PDF-to-Office reconstruction remains outside this milestone. |

## Reproduction and evidence

Run from the native Mac checkout. Below, evidence paths start under `artifacts/` and `V` means `verification/macos/da3a9ff8fd6d6524ebd04d80521dc09f49c3c519`. `APP` means the
reviewed app path for the edition being exercised.

- `sh apps/macos/package.sh core` and `sh apps/macos/package.sh office` exited 0. See `macos/da3a9ff-core-package.log` and `macos/da3a9ff-office-package.log`.
- `sh apps/macos/test-file-operations.sh --cross-volume` exited 0. See `macos-archive-tests/file-operations.log`. Rehearsals used disposable, separately mounted storage.
- `"$APP/Contents/MacOS/Tabrilo" --desktop-check "$PWD/tests/fixtures/navigation.pdf" "$PWD/artifacts/$V/core-desktop"` exited 0. See `V/core-desktop/desktop.json` and native
   window captures.
- `sh apps/macos/test-finder.sh "$APP" --replace-test-clipboard` and `sh apps/macos/test-actions.sh "$APP" --replace-test-clipboard` exited 0. See
   `macos-finder/run.0ZkVDIhO/desktop.log` and `macos/actions/run.l8kwJSdc/actions.json`.
- `NativeActions "$APP" "$EVIDENCE" --measure-launch` exited 0 twice. See `V/launch-first/launch.json` and `V/launch-repeat/launch.json`. Launch to usable Home took 337 and
   334 ms. Wheel opening took 0.63–3.43 ms during a batch. Cancellation returned in 24.2 ms with 1 completed and 15 cancelled. Resident memory went from 91,488,256 to
   165,167,104 bytes during this run.
- Each extracted app ran `--self-check tests/fixtures/navigation.pdf` with a system-only PATH. See `V/{core,office}-media/{receipt,independent}.json`. PDFium/pypdf and Pillow
   decoded outputs independently.
- Core ran `--editor-check` and a separate native receiver pasted the result. See `V/core-editor/{receipt,editor,independent}.json`. Both archive helpers decoded real
   fixtures, see `macos-archive-tests/da3a9ff8fd6d6524ebd04d80521dc09f49c3c519/packaged-{core,office}.json`.
- Office ran `--office-check tests/fixtures` before and after installed replacement. See `V/office-page-comparison/comparison.json` and `V/widget-desktop/appearance.json`.
   Eight native images compared against Poppler and PDFium. AppKit raster tests covered both a generated note and a transparent form appearance, including rotation.
- Installed rehearsals used `sh apps/macos/rehearse-update.sh "$APP" accept` for each edition and `sh apps/macos/test-edition-switch.sh "$CORE" "$OFFICE"`. Core
   `macos/rehearsals/53728744-b542-44f8-8b5b-25e8d477c4e5`, Office `macos/rehearsals/75c8a760-b51b-436e-a25f-448a2b89294d`, and
   `macos/edition-switch/4CCE793F-9A9B-4E32-AC0E-851077AD7AFF/result.json`.
- All seven Core negative/interruption cases exited 0. See `macos/da3a9ff-core-{tampered,truncated,stale,wrong-os,wrong-arch,wrong-edition,cancel}.log` and
   `macos/da3a9ff-office-tampered.log`. Rehearsal Accessibility/Input Monitoring were denied both before and after replacement. Continuity of granted permission is
   unverified.
- Source materials restore verified 157 archives. See `macos/office-source-materials.log`. The pinned native version check, documentation self-test, manifest/actionlint
   checks and `git diff --check` exited 0.
- Executable commit passed [Windows](https://github.com/KarabulutUmut/tabrilo/actions/runs/46170581227), [native
   macOS](https://github.com/KarabulutUmut/tabrilo/actions/runs/46170581283) and [C# CodeQL](https://github.com/KarabulutUmut/tabrilo/actions/runs/46170581243). Final PR
   checks are attached to the handoff commit.

`macos/da3a9ff-installed-updates.json` indexes all 10 installed cases. The Office `independent-after.json` sits beside its consent and removal receipts.
The local `V/review-packages.json` pairs both ZIP hashes with verified executables and installed test receipts.

## Next actions

1. Owner reviews the exact packages and the draft PR on the preferred desktop. The guide is at `~/Developer/Tabrilo-Owner-Guide.md`.
2. On a suitable setup, test another display and live TCC revocation/granted update continuity. Optional standalone Core renderer verification requires an existing compatible
   /Applications install. VoiceOver stays off unless the owner elects to revisit it.
3. Revisit visual redesign after functional acceptance. Public distribution decisions remain separate.
