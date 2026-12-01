# Tabrilo review status

The canonical Mac installation is `~/Applications/Tabrilo.app`, version 0.2.2, build 1796127222.
Executable source: `3fcf7a2bb347b63e1a9469f043bed1e053fd8e10`. The app and its worker retain the Core identities.
The review ZIP is 5,605,543 bytes, SHA-256 `dc27ba8af63e18a3dba723c6b6d2301478074fa9daeda68c93d4b0a6d751b318`.
It is arm64, targets macOS 15+, uses an ad-hoc app signature and has no production feed.
The [draft PR](https://github.com/KarabulutUmut/tabrilo/pull/9) remains the review boundary.
The [previous handoff](https://github.com/KarabulutUmut/tabrilo/blob/03b31ddd653c10b3f7cda5dcfe47e13978daeb96/STATUS.md) preserves the 0.2.1 package and desktop evidence.
Windows 0.2.0 remains owner-accepted. Its installer, rendering and updates retain their own tests.

## Verified on the owner MacBook

Apple M3, Mac15,3, macOS 26.6.2 (25G83), native arm64 and a 1512 × 982 point Retina display.
Run from the checkout. In the paths below, `V=artifacts/verification/macos/single-app` and `A="$HOME/Applications/Tabrilo.app"`.
The two review ZIP/receipt pairs remain under `artifacts/package/macos/<source>/core`.
The rollback revision is `98fa15692648b08b6215d561fcef1ae4d70d4fea`, version 0.2.1, build 1796072638.

| Area | Result and local evidence |
| --- | --- |
| Starting point | No running Tabrilo. The last-used Office 0.2.1 package and only owner preferences file identified the migration source. Found 25 project bundles and 23 indexed paths before building. `$V/initial-discovery.json` |
| Migration | Both defaults domains and existing JSON were snapshotted under `~/Library/Application Support/Tabrilo Owner Migration`. The active Dark profile, default bindings, background mode and empty enabled history carried over. Two migrations preserved subsequent state. `$V/state-preservation.json` |
| Glass | The old dark wheel reproduced the near-solid result over colored stripes. Lighter disk/sector tint and material opacity let those stripes show through. The native mask, mode geometry and 0.12 rejection shield remain in place. |
| Comparison | `artifacts/macos-finder/run.0niCeX1F/held-{light,dark,detailed}.png` shows the 0.2.1 baseline. `run.OmBEMzeL/` under the same parent shows the 0.2.2 wheel during a real held Finder drag following normal Launch Services startup. Runtime AX help reported frosted, both display flags false. `$V/keyboard/wheel-treatment.json` identifies each keyboard capture. |
| Finder | All three modes, outside over a real receiver, center, gap, Escape, edge clamp and leave/return passed with Home open and closed. Ordinary transfers still reached the receiver. Valid releases produced one independently decoded JPEG and preserved the original hash. |
| Test conditions | The trusted-driver full suite exited 0 in `run.SridDwdn`. The normally launched Home-open run passed all six cases, then stopped on an unexpected fixture selection. The fresh Home-closed and Float run exited 0 in `run.GeWNp3xB`. The clipboard opt-in was omitted. |
| Permissions and search | Following the owner's grant, fresh normal launch reported Accessibility and Input Monitoring true. System Settings showed one enabled Tabrilo row. Applications search showed one result and activated the Finder-launched PID 26145 at the canonical path. `$V/{grant-recheck.txt,search-and-cleanup.json,registration.json}` |
| Office | Version 26.8.3.1 with the upstream signature was copied intact to the Core worker’s versioned Application Scripts folder with licenses, source manifests and receipt. DOCX and PPTX exported two-page PDF, PNG and JPG offline on both real app versions. Eight decoded page images matched across the upgrade, and instrumented links received zero connections. |
| Promotion | Actual 0.2.2 → 0.2.1 → 0.2.2 replacement and repeat promotion retained the exact preferences hash and selected engine. Missing/incompatible selections failed safely. `$V/{update-commands.json,before-independent.json,after-independent.json,incompatible.json}` |
| Sparkle | An isolated same-identity signed replacement relaunched build 10002 and converted both fixtures before and after with its separately installed engine. `$V/sparkle.log` and `artifacts/macos/rehearsals/5ef1fbd5-0316-43b9-a97a-d6f829ff0943/`. Wrong-edition and tampered offers retained build 10001 and its exact executable hash. See `$V/{wrong-edition,tampered}.log`. There is no public component updater. |
| Cleanup | Archived 18 development apps, eight expanded package apps, seven ZIPs and 39 synthetic rehearsal directories. 7,335,843,673 logical bytes moved on the same volume, zero reclaimed. The two manifests include exact restore paths and sizes. `$V/{archive-path.txt,final-archive-path.txt}` |
| Retention | One owner app, current and rollback Core ZIPs with receipts, both profile snapshots, live engine, previous separately installed test engine, pinned caches, source materials and bounded evidence. The archive is under `~/Library/Application Support/Tabrilo Build Archive.noindex`. Nothing entered Trash. |

## Reproduction

- `sh apps/macos/package.sh core` and `sh apps/macos/install-review.sh "$PWD/artifacts/package/macos/3fcf7a2bb347b63e1a9469f043bed1e053fd8e10/core"` exited 0. Launch with `open "$A"`.
- `python3 -B tests/macos/test_review.py` and `python3 -B apps/macos/migrate_profile.py --primary office` exited 0.
- `python3 -B "$V/accept-update.py"` recorded the real version transition, system-only conversion PATH, independent decoders, exact commands and exit codes. Use fresh output paths for new conversions.
- `TABRILO_FINDER_LAUNCH_SERVICES=1 sh apps/macos/test-finder.sh "$A"` exercises the normally launched app. Set `TABRILO_FINDER_PHASE=background` to repeat the Home-closed phase. Quit the owner app first.
- `"$A/Contents/MacOS/Tabrilo" --desktop-check "$PWD/tests/fixtures/navigation.pdf" "$PWD/$V/keyboard"` exited 0 in a fresh directory, including shortcut dispatch and keyboard screenshots.
- `TABRILO_REHEARSAL_ENGINE="$HOME/Library/Application Scripts/com.karabulutumut.tabrilo.core.office-worker/26.8.3.1/LibreOffice.app" sh apps/macos/rehearse-update.sh "$A" accept` exited 0.
- `python3 -B apps/macos/clean_review.py --rollback 98fa15692648b08b6215d561fcef1ae4d70d4fea --apply` exited 0. The earlier pass kept the last-used Office bundle until the grant was verified.
- With `.tools/pwsh-7.7.0/pwsh -NoLogo -NoProfile -File`, both `scripts/check-docs.ps1 -SelfTest` and `scripts/check-manifests.ps1` exited 0.
- Executable revision CI passed [native Mac](https://github.com/KarabulutUmut/tabrilo/actions/runs/46644110197), [Windows](https://github.com/KarabulutUmut/tabrilo/actions/runs/46644109736) and [CodeQL](https://github.com/KarabulutUmut/tabrilo/actions/runs/46644109939).

## Next actions

1. Owner reviews the held Finder wheel over everyday content and accepts or requests changes to its appearance.
2. Check physical macOS 15 visuals and mixed-scale dragging when suitable hardware is available.
3. Adopt the one-app wording on Windows and visually verify WPF material and Explorer behavior on a Windows desktop.
4. Before public distribution, approve publisher credentials and redistribution materials, establish app/component delivery, verify signed packages and authorize publication.
