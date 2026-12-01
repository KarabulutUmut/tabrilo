# Tabrilo review status

The owner accepted Windows 0.2.0 and the Mac glass wheel. The Mac single-bundle implementation merged in PR #9.
[Windows review PR #12](https://github.com/KarabulutUmut/tabrilo/pull/12) starts at merged main `6b16d0f284cae0e7cd042f71ca62220a456b7689`.

## Windows installation and evidence

Windows x64 0.2.4, build `20261201-222133-e8f094bb`, executable source `bf5c5c1495f5a79dd9ece1de20724337d8ebc03c`.
Launch Start → Tabrilo or `%LOCALAPPDATA%\Programs\Tabrilo\versions\0.2.4\Tabrilo.exe`. One per-user installation includes offline Office.
The local review receipt is `artifacts/verification/windows-bundled/windows-x64.json`. Its installer and executable fields are absolute paths.
Setup SHA-256 `48ACFB3C96704EE9DF4ED72DE610D5745EB332BBEE628A07F9AC7E0F1CF77AC9`.
Setup is 622,258,189 bytes. Payload files total 1,879,659,055 bytes. The installed files total 1,879,718,157 bytes.
Receipt SHA-256 `6CEEB89E2B9774AC8EEBCED8C15494034EA3DC2A8549A2814AEFFD2E65F76914`.
Verified with evidence on Windows 10 22H2 x64 build 19045.6466, PowerShell 7.6.9, .NET SDK 10.0.404 and NSIS 3.13.
The commands and rollback hashes are in the external Windows owner guide. Local evidence below is relative to the review receipt's directory.

- Fresh Setup preserved the owner's preferences byte for byte. `installed.json` identifies the installed executable, receipt digest and size. The standard Start shortcut was checked against that path.
- Core and Office migration used the actual retained 0.2.0 binaries from `ff2c490391384158a15bdd1a9694541c8728a1bb`.
  Both newer manual installs preserved settings, history and the export, rendered both Office fixtures, then uninstalled under isolated identities.
  See `installed-verification.txt` for Core and `retained-office-migration.log` for Office. Legacy Core uses newer Setup explicitly.
- The signed, isolated 0.2.4 → 0.2.5 rehearsal rejected truncated and tampered downloads, then upgraded after both consent dialogs and relaunched.
  The signed Setup was 622,260,062 bytes. Peak private commit for the interactive updater was 118,165,504 bytes. See `full-update.log`.
- `release-tests.txt` records 21/21 native checks, including nine independently checked split pages, original hashes, archive containment and rollback ownership.
  Receipt repair, conflicting same-version packages, unrelated files and uninstall passed in `artifacts/tests/Tabrilo-Receipt-Test-190001845357422aa745de9c414bb84c`.
- `home-open`, `home-closed`, `desktop-home-open` and `desktop-home-closed` contain native input and wheel captures.
  All 20 Explorer and Desktop drags preserved original hashes and the empty receiving folder. Returning to a valid sector produced one independently decoded JPEG.
- `installed-glass.json` measured background stripe contrast dropping from 255 to zero within the acrylic circle.
  The two underlying colors still differed by 67 inside the wheel. All four outside corners matched the undisturbed background.
- `actions-b99956f4/actions.json` covers the six Actions, including external Explorer paste, Unicode paths, Windows Share dismissal, Float drag-out, Terminal cwd and Move collision/cancellation.
  `final-clipboard.json` compared undo/redo masks in Paint and Save copy. All 7,000 pixels matched. `stale.log` verified two current masks after an older preview.
- With no external engine setting, the installed app published both two-page Office fixtures as PDF, PNG and JPG.
  `independent-office.json` records both page-two links and decoded images. Active cancellation and rejected input left zero workers or profiles in `office-lifecycle.json`.
- `performance.json` compares the retained full 0.2.0 and installed 0.2.4 on identical DOCX input.
  Home was usable in 1.632/0.957 s, idle private commit was 84.0/82.6 MB, and first/repeat PDF took 22.15/12.23 s and 11.68/11.74 s, respectively.
  Zero idle renderer processes. Two 24-open runs under image load had medians of 35.2 and 60.5 ms, maxima of 109.2 and 152.4 ms (0.2.0 medians 46.9–52.8 ms).
- Installed Split, Organize and Merge produced 1, 4 and 6 pages with verified text/order and rotation. The Jobs results identified both QR payloads on each page.
  See `pdf-56cec9eb/report.json`. `archive-check.log` records extraction and rejection with the sentinel intact.
  After verification, `profile-restored.json` confirmed the original profile bytes and 19 recent entries.
- Local displays were both 96 DPI with nonnegative origins. Physical mixed-DPI, negative origins and a second local volume remain unverified.
  CI exercises a real cross-volume transfer and system accessibility settings on disposable Windows runners.
- `security.json` reports zero open code, dependency or secret scanning alerts. Archive alert #1 was fixed on main. CodeQL covers C#.

## macOS installation and recovery

The canonical app is `~/Applications/Tabrilo.app`, version 0.2.3, build 1796149906, source `4e59c19720bcf880efc07bd685aedf3999c6978f`.
The arm64 ZIP and `review.json` are under `artifacts/package/macos/<source>/core`. The ZIP is 330,622,213 bytes and the app contains 820,749,995 regular-file bytes.
ZIP SHA-256 `d0317c1c8ca276aa251c963f5a46eb7c4ef70d76ca5c6d0663c461824fa2b9d3`.
The actual 0.2.2 recovery ZIP, build 1796127222, source `3fcf7a2bb347b63e1a9469f043bed1e053fd8e10`, remains at the same package root.
It is 5,605,543 bytes, with 14,880,204 installed file bytes. The external engine and its selection remain available for recovery.
The external Tabrilo Owner Guide has the launch, build, install, test and recovery commands.

## Verification on the Apple M3 MacBook, macOS 26.6.2

Evidence is under `artifacts/verification/macos/bundled/sealed`. Command receipts contain arguments, exit codes and output paths.
The package passed ZIP round-trip inventory, executable modes, symlinks, nested signatures and renderer substitution/corruption failures.
With a clean profile, both two-page fixtures exported PDF, PNG and JPG. Independent checks decoded every page with pypdf, Poppler and Pillow.
They confirmed distinct second pages, passive links, page fields and preserved input hashes. Instrumented hyperlinks received zero connections.
During installed conversions, 122 Dock samples included 65 with the renderer running, zero extra Dock items and zero remaining processes after cancellation and failure.
The DOCX worker produced its first and repeat PDFs in 3.331 s and 2.777 s, versus 5.957 s and 2.806 s on 0.2.2. These are individual samples.

The signed local migration used the actual 0.2.2 executable and a 330,623,003-byte archive. Sparkle replaced and relaunched it after consent.
The new app converted both formats with the old external engine unavailable. Shortcuts, history, preferences and the synthetic export survived.
The locked local recovery restored the original binary and settings, then converted with the old engine. Canonical promotion preserved the owner profile hash.
Signed-feed scheduling, opt-out, cancellation/retry, tamper rejection and blocked redirects passed. Incompatible channel, architecture, minimum OS and stale offers were rejected.
Native file publication and cross-volume tests, profile migration, workflow manifests and the documentation validator with failure cases passed.

## Native desktop evidence

Normal LaunchServices launch reports Accessibility and Input Monitoring enabled after the owner's grant for this ad-hoc build.
Home was usable in 0.304 s at 99,664 KiB idle RSS, versus 0.372 s at 99,760 KiB on 0.2.2.
Native Finder drags switched Convert, Tools and Actions with Home open and closed. Outside, center, gap and Escape cancellations preserved the source and receiving folder.
Leaving and returning published exactly one adjacent JPEG. Float copied one file with matching hashes. Keyboard and Finder captures show the frosted wheel.
Applications search showed one Tabrilo result and activated the same canonical process as Finder. Accessibility showed one enabled Tabrilo row.
The embedded renderer had no application-search entry, document handler, login helper or Dock item. Independent Office installations were preserved.
The installed receipts, captured wheel treatments, permission readback and Finder evidence path are in the `installed` directory under the evidence root.
Physical macOS 15, mixed-scale displays and VoiceOver remain unverified. External clipboard replacement was outside this run.

## Handoff

1. Complete Windows owner functional and visual acceptance on [PR #12](https://github.com/KarabulutUmut/tabrilo/pull/12). [Final-head checks](https://github.com/KarabulutUmut/tabrilo/pull/12/checks).
2. Before distribution, approve Magick source/link delivery, Microsoft CRT entitlement, LibreOffice corresponding source delivery and the Windows App SDK inventory.
3. Decide native signing for both platforms. Configure approved production public keys and feeds, prepare protected draft-release automation, then verify downloaded signed assets and installed updates before public promotion.
