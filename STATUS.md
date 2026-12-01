# Tabrilo review status

The owner accepted the installed 0.2.2 Mac app, including the glass wheel, Finder gestures, one search result and one enabled Accessibility entry.
The bundled candidate is under verification on [PR #9](https://github.com/KarabulutUmut/tabrilo/pull/9).
The [accepted baseline handoff](https://github.com/KarabulutUmut/tabrilo/blob/a0ab4543ee550c495d00efef06397018e6a9876f/STATUS.md) indexes its package and desktop evidence.
Windows 0.2.0 remains owner-accepted.

## Installed baseline and recovery

Tabrilo 0.2.2, build 1796127222, source 3fcf7a2bb347b63e1a9469f043bed1e053fd8e10.
Its review ZIP under `artifacts/package/macos/<source>/core` is 5,605,543 bytes.
SHA-256 `dc27ba8af63e18a3dba723c6b6d2301478074fa9daeda68c93d4b0a6d751b318`.
The external signed engine and owner profile remain available for recovery.

## Current verification

On the Apple M3 MacBook running macOS 26.6.2, the bundled development app converted both two-page fixtures to PDF, PNG and JPG.
The live cancellation check observed the worker and renderer exit. The local update URL policy suite passed.
Evidence is under `artifacts/verification/macos/bundled`. Final packaged, migration, Finder and exact-head CI checks are pending.

## Next actions

1. Verify and promote the canonical bundled package, rehearse rollback and collect final desktop and update evidence.
2. Merge through PR #9 after the acceptance gates pass.
3. On Windows, adopt the one-app wording and verify WPF material and Explorer behavior on a native desktop.
4. For public release, approve redistribution, publisher signing and production trust, then test actual hosted updates.
