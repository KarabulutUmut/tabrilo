# Tabrilo review status

The owner accepted the corrected installed Windows 0.2.8 and native Mac glass appearances. Windows 0.2.0 remains the functional baseline. The Mac single-bundle implementation merged in PR #9.
[Windows review PR #12](https://github.com/KarabulutUmut/tabrilo/pull/12) starts at merged main `6b16d0f284cae0e7cd042f71ca62220a456b7689`.

## Windows installation and evidence

The owner approved the current wheel, highlights, captions, typography and overall UI on both platforms. Preserve them.
Start opened the installed 0.2.8 and the profile remained byte-identical with 19 recent entries. Offline exports passed with the installed renderer.
The verified 0.2.4 and its 39 reproducible caches were removed, freeing 1,880,450,182 file bytes. The install root now holds 0.2.8 and recovery 0.2.7 in 3,759,903,427 bytes.
See the local owner guide for the installed build, current shortcut, recovery executable and exact installer hashes.

The readability package is 0.2.8 build `20261210-212010-4b8c3c2a`, source `d2c3f8ea968ca28caa59eb4efec30a566c8116da`.
Windows CI, native Mac packaging and CodeQL passed for that source. The local processing suite passed 21/21, including real offline Office exports.
The current evidence directory is `artifacts/verification/owner-review`. It includes private owner-specific data. Keep it off GitHub.
- `windows-wheel-comparison.png` compares the original 0.2.4/0.2.7 wheels and the first 0.2.8 preview in composed windows.
- `readability-comparison.png` shows both 0.2.8 builds on matched backdrops. On charcoal in the light app theme, sampled JPG contrast rose from 1.69 to 14.70.
- `readability-desktop.log` records a native desktop run with glass required. The driver also checks ink contrast against both black and white backdrops.
- `installation-before.json` and `installation-after.json` record the original 0.2.4 install and first daily upgrade. Profile bytes matched.
- Five obsolete isolated installation remnants and one isolated fixture profile were removed. The main LocalAppData profile is preserved.
- Four consecutive full installs measured 1,879,957,327, 3,759,914,648, 3,759,914,647 and 3,759,914,652 bytes.
  Both retained executables passed self-checks. The isolated uninstall passed. See `retention-053338e/measurements.json`.
- The previous 0.2.4 physical 20-case Explorer/Desktop matrix remains historical evidence under `artifacts/verification/windows-bundled`.
  The owner deferred physical Explorer/Desktop cases for PR #12 on accepted Windows 0.2.8, **0/20 completed**. Historical 0.2.4 passed 20/20.
  Two hosted Explorer cancellations at `3a2c890` used an isolated build. Mixed-DPI and negative-origin monitors remain open.
  Keep the matrix for future regressions. Investigate file loss or accidental moves immediately. No repeat acceptance requested.

## Final Windows checks

The accepted Setup SHA-256 is `5D0F77E3058E085C8D083B6DFAE39A6A87A9F53A253BD110D954178C7810DDD5`.
Start and the running executable matched the corrected payload. Daily cache was empty. Nothing was reinstalled on the daily identity.
Private evidence lives under `artifacts/verification/final-windows`. On Windows 10 build 19045, ordinary Quit left zero new bytes
during transfer and after verification. Forced termination left 655,360 and 622,387,109 bytes respectively. Another partial run left 3,145,728 bytes.
The new isolated handoff ran full Setup with a test update signature. The daily build predates interruption fixes. The disposable installation and profile were removed. Both daily registered versions remained.
The synthetic installer retained unknown, altered, linked, incomplete and locked entries. The offline release fixtures reject altered feeds, receipts and bytes.
The first hosted run found a partial name still visible immediately after forced exit and a sampler racing a retiring directory.
The transfer now unlinks its name even with another reader open. The sampler avoids retiring versions and records vanished stages.
Use the external owner guide for measurements and final CI links. Native publisher, hosted delivery and physical drag evidence remain distinct.

## Maintenance and release preparation

[PR #10](https://github.com/KarabulutUmut/tabrilo/pull/10) updates the verified CodeQL pin. Merged at `8b56388` after verification of both v4.39.5 pins and required checks.
[PR #11](https://github.com/KarabulutUmut/tabrilo/pull/11) combined image, archive and PDF dependencies. PDFsharp 6.5 caused five Windows license-test failures.
PR #12 updates SharpCompress and Magick.NET independently, keeps PDFsharp 6.2.4 and separates grouped updates. Its locked NuGet advisory report contained no findings.
The native audit checks 11 release and platform-specific package pins, including both Office digests. The old scheduled job returned HTTP 403 before qpdf's result. Its log did not contain rate-limit headers.
The current audit includes authenticated, host-scoped requests, bounded retries and component diagnostics. qpdf and the .NET SDK/runtime were serviced.

Mac restoration verifies TDF's signed arm64 rebuild, revision `082986e0cae7a351ff1aec9515dba3c453aec5c0`. Windows retains the independently verified MSI.
Clean native packaging and offline exports passed at integration `053338e`. The two-asset rehearsal at that commit is recorded in `preview-053338e/candidate.json`.
The Mac renderer source archives, codec sources, static replacement inputs and 21 deployed Windows App SDK files are indexed locally.
The replacement libde265 build linked successfully and decoded HEIC. Recipient delivery and CRT entitlement still need approval.
The production keys and feeds are unset. Preparing a future protected draft requires separate authorization, native verification records and approved bytes.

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

1. Verify the coordinated rehearsal and live native audit on the integrated tree. Test signatures cannot authorize the unsigned preview.
2. Verify main push checks, runtime dependency graph and alerts. Close #11 as superseded once the compatible versions land.
3. Approve recipient access to matching sources and replacement materials, and confirm Microsoft redistribution rights.
4. Choose publisher identities and updater key custody. Before public promotion, verify anonymous downloads and installed updates on both native platforms.
