# Tabrilo review status

The owner accepted the Mac 0.2.2 glass wheel, Finder gestures, one application search result and one enabled Accessibility entry.
Windows 0.2.0 remains owner-accepted. [PR #9](https://github.com/KarabulutUmut/tabrilo/pull/9) contains the bundled Mac implementation.

## Installation and recovery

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

1. Use the normal protected merge of [PR #9](https://github.com/KarabulutUmut/tabrilo/pull/9) as the Windows baseline. The [PR checks](https://github.com/KarabulutUmut/tabrilo/pull/9/checks) identify the final tested head.
2. On native Windows, finish single-app wording, WPF material and Explorer drag, clipboard and update verification against the shared contracts.
3. Before public distribution, complete component redistribution review, publisher signing and notarization, production trust and an actual hosted signed update.
