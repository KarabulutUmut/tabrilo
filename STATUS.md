# Tabrilo status

## Source-only distribution

[README](README.md) is the single source for everyday setup, launch and manual updates.
Windows uses the source-built `artifacts/local/windows-x64` payload in the active checkout.
Apple Silicon uses the source-built `~/Applications/Tabrilo.app`. A development build is optional and checkout-only.
Keep each daily app, user profile and required receipts intact. Builds leave startup choice and privacy grants alone.
There is no in-app updater or binary distribution workflow. Old manual build receipts remain part of recovery.
[PR #22](https://github.com/KarabulutUmut/tabrilo/pull/22) merged at `d5a3b32` with passing native checks and CodeQL.

## Earlier Mac installation evidence

Verified with evidence on Apple Silicon, macOS 26.6.2, Xcode 27.3 and system Python 3.9.6.
Local logs under ignored `artifacts/source-install-check/` are separate from CI. Destructive tests use disposable homes.
A clean public clone with a local review upstream built `f548e8e` using `sh apps/macos/build.sh --install` twice.
Both runs exited 0 with one signed app and no checkout app or staged predecessor (`initial.log`, `repeat.log`).
`sh apps/macos/build.sh` exited 0 and left the installation receipt unchanged (`developer.log`).
The clean clone advanced to `7a721bb` and removed the verified development copy (`fast-forward.log`, exit 0).
Self-check and Office exports exited 0. Pillow and pypdf independently verified distinct pages, text and links.
See `verification.json` for commands and `github-layout.json` for the two original README images at three viewport widths.

At `7a721bb`, killing an installer during compilation, receipt preparation, staging, deletion or final commit
blocked two retries per case. Evidence is under ignored `artifacts/install-recovery/`.
`/usr/bin/python3 -B tests/macos/test_source_install.py -v` exited 0 with 25 tests (`transactions.log`).
These exercise real same-volume exchanges and child-process termination with synthetic applications.
The suite checks repeated interruptions, incomplete cleanup, changed files, links, legacy proof and competing locks.
After killing a real compiler process group during `--install`, the first recovery found an empty Xcode-created
SwiftPM directory with mode 0777. The corrected guard accepts only that empty tooling directory.
At `6e0522f`, rerunning `sh apps/macos/build.sh --install` in the same disposable home exited 0,
validated the installed app and left one receipt (`kill-build.log`, `compiled-recovery.log`).
Unrecognized material from a build without ownership records needs inspection. Never discard an unverified path.

## Source replacement verification

Implemented on both platforms. See the [Mac workflow](https://github.com/KarabulutUmut/tabrilo/actions/workflows/macos.yml)
and [Windows workflow](https://github.com/KarabulutUmut/tabrilo/actions/workflows/windows.yml) for results by revision.
The hosted source jobs use clean GitHub clones, repeat builds and a disposable upstream for fast-forward checks.
Same-tree integration checks cover revision changes only. Use the Mac workflow’s optional full ancestor SHA
for real migration, including an older checkout app, signed installation, profile and receipt.
The Windows equivalent uses an isolated old checkout tracking the candidate and the README update command.
Check both final outputs for updater dependencies. Reject modified output, corrupt qpdf and busy builds.
Run renderer tamper tests on disposable copies. CI never uploads runnable apps.

Verified locally on Windows 10 x64 with SDK 10.0.405 during removal. The Release suite with bundled Office
passed 20 groups after retiring two installer-only groups. Both PNG and JPG now cover both pages.
The desktop driver uses an isolated legacy profile. The owner confirmed MacBook adoption at `d5a3b32`.
The Windows graphics bindings do not require a Mac rebuild.

## Windows drag switching

The change merged in [#19](https://github.com/KarabulutUmut/tabrilo/pull/19). Evidence is ignored under
`artifacts/verification/drag-alttab/`. See `commands.json` and `environment-before.json` for commands and environment.
On Windows 10 Home 19045.6466 x64, PowerShell 7.6.9 and SDK 10.0.405, the Release suite passed 22/22
with bundled Office. A regression test reproduced the simulated AltGr Control opening Tools before the correction.
See `altgr-before.log`, `release.log` and `decode.log`. Both original WebPs are unchanged. Offline Edge previews
at 1280, 390 and 320 px show them together before Quick start (`readme.json` and `readme-*.png`).

Verified with evidence from owner-operated Explorer and Desktop drags, separate from automated keyboard checks.
The prior daily build blocked a drop. With Tabrilo quit, Explorer moved the baseline PNG. The isolated candidate
matched that move with Home open and closed, slow repeated Tab, Alt then Shift+Tab, German AltGr and a Desktop drag.
Each file arrived once with its original SHA-256 and no extra output. See `native.json` and `verified-moves.json`.
The owner also reported success with both release orders, a fresh Alt tap after switching, Ctrl and mouse-up first.
After acquisition, outside, center, gap and Escape cancellations left the receiver empty. Returning to JPG on
sample 11 produced one adjacent JPEG. All 20 disposable source hashes were accounted for (`wheel-files.json`).
The WPF suite separately exercised 24 keyboard wheels across two displays (`artifacts/tests/20261218-011818-8988`).
A second receiving app was not independently verified. Keep the historical 0.2.8 campaign deferred.

## Prior Windows verification

Windows 10 Home 22H2 x64 build 19045.6466, PowerShell 7.6.9 and SDK 10.0.405 passed clean source builds.
Historical evidence under ignored `artifacts/source-check/` covers repeat and fast-forward builds, refusal of a
damaged cache or busy file, native processing tests (21/21) and independent verification of Office exports.
[PR #18](https://github.com/KarabulutUmut/tabrilo/pull/18) records those earlier source-install checks.

## Preserved desktop references

The owner approved both native glass treatments. Windows 0.2.0 is the functional baseline.
Windows 0.2.8 build `20261210-212010-4b8c3c2a` from `d2c3f8e` and its 0.2.7 recovery build are historical.
Both installer-based copies were removed during the migration to the source-built Windows app.
Historical private evidence under `artifacts/verification/owner-review` and `artifacts/verification/final-windows` includes
native contrast captures and historical profile preservation evidence. Keep it off GitHub.
Physical Windows Explorer/Desktop checks on 0.2.8 remain owner-deferred, **0/20**. Historical 0.2.4 passed 20/20.
Hosted keyboard tests and prior cancellation checks cannot substitute for that matrix. No repeat acceptance was requested.

The historical Mac desktop reference is 0.2.3 build 1796149906 from `4e59c19`.
Historical evidence under `artifacts/verification/macos/bundled/sealed` covers the M3 MacBook on macOS 26.6.2,
independent page decoding, installed migration and recovery, Finder ownership, cancellation and permission readback.
Existing desktop evidence applies to those installations. The new CI runs do not establish physical Finder or Explorer behavior,
privacy grants after a rebuild, mixed-scale displays, external clipboard replacement or VoiceOver.

## Maintenance

Keep MIT-licensed PDFsharp 6.2.4. [PR #24](https://github.com/KarabulutUmut/tabrilo/pull/24) failed PDF creation,
reading and Office tests with `PdfSharpLicenseException` on 6.5.1. Review future versions individually.
Keep dependency changes separate. Review each new pin, license and lockfile, then repeat native source verification.
Check Windows graphics changes against the inventory, notices and native PDF and Office exports.
Preserve the accepted desktop behavior and keep physical interaction evidence separate from hosted checks.
