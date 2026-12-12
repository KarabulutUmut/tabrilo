# Tabrilo status

## Supported distribution

Tabrilo is a public, source-only GitHub project. [README](README.md) owns the build, launch and manual update commands.
[PR #16](https://github.com/KarabulutUmut/tabrilo/pull/16) starts from `987b42d` and keeps the native application code unchanged.
[Draft #15](https://github.com/KarabulutUmut/tabrilo/pull/15) remains separate. Only its Windows runtime notice correction
and relevant first-use guidance carry forward. Dependencies, pins, lockfiles, updater identities and feeds are unchanged.
No binary publication, startup registration, installer promotion, credential setup or release rehearsal is part of this handoff.

## Source build verification

Native Windows 10 Home 22H2 x64 build 19045.6466, PowerShell 7.6.9, Git 2.56.0.windows.4 and SDK 10.0.405 on PATH.
Evidence is ignored under `artifacts/source-check/`. No existing installation, profile or recovery copy was used as a fixture.
Cloned the public repository, checked out the review branch from a local remote and ran `.\scripts\build-local.ps1`.
The first run produced the full local payload but exposed a stale zero-byte lock. The corrected helper explicitly sets delete-on-close.
After removing that verified empty test lock, `git pull --ff-only` advanced `aaf0456` to `6de4b10`.
The initial, fast-forward and repeat builds each exited 0 with a 1,877,281,780-byte output.
The repeat checkout totaled 3,574,421,323 bytes and contained one published output. See `initial.log`, `fast-forward.log` and `repeat.log`.
The six exceptions listed in [Microsoft's Windows .NET notices](https://github.com/dotnet/core/blob/main/license-information-windows.md)
were present in the x64 output. See `initial-measure.log`, `fast-forward-measure.log` and `repeat-measure.log`.
A damaged qpdf cache and an exclusive access conflict each returned 1. App and receipt hashes matched, then
`Tabrilo.exe --self-check` returned 0. See `refusals.log`. Local Home was deliberately left closed.
The additional checks at `4970e10` passed another fast-forward rebuild with one output (`current.log` and `current-measure.log`).
With `TABRILO_TEST_OFFICE` pointing to the local payload's `tools/office/program/soffice.com`,
`.\scripts\test.ps1 -Configuration Release` exited 0, 21/21. See `tests.log` and the clone's `artifacts/tests/20261212-173107-28388/office`.
pypdf and Pillow confirmed distinct second pages, expected text and decodable JPEG/PNG exports (`decode.log`).
`.\scripts\test-office-integrity.ps1 -Payload .\artifacts\local\windows-x64` exited 0 (`office-integrity.log`).
The installed upgrade, separate photo sample and cross-volume move were outside the local suite.

### GitHub Actions

Verified with evidence at `6de4b10` on [Windows](https://github.com/KarabulutUmut/tabrilo/actions/runs/49003718594),
[macOS](https://github.com/KarabulutUmut/tabrilo/actions/runs/49003718533) and [CodeQL](https://github.com/KarabulutUmut/tabrilo/actions/runs/49003718530).
See the [current PR checks](https://github.com/KarabulutUmut/tabrilo/pull/16/checks) for subsequent guard and documentation changes.
Both native `./scripts/test-source.ps1` jobs exited 0 with fresh public clones. Each used the documented build command on
the PR revision, repeated it, rejected a damaged dependency and unknown output, then ran `git pull --ff-only` and rebuilt.

- Windows Server 2025 x64 launched `artifacts/local/windows-x64/Tabrilo.exe` on a disposable desktop.
  Home produced a decoded JPEG from HEIC and two-page PDFs from DOCX and PPTX, preserving input hashes and page-two links.
  A locked executable prevented replacement. The separate native tests covered high contrast, fallback and cross-volume cancellation.
- Apple Silicon macOS 15.8.3, Xcode 16.4 and Git 2.56.1 ran `sh apps/macos/build.sh`.
  Initial and repeat builds measured 1,176,817,616 checkout bytes, including 820,602,571 output bytes.
  `open artifacts/development.noindex/core/Tabrilo.app` launched the correct process and blocked a live replacement.
  The app's `--self-check` and `--office-check` verified image conversion, two-page PDF, PNG and JPG exports and intact sources.
  Temporary media and Office results stayed in the runner's `media` and `office-results` directories.

`./scripts/check-docs.ps1 -SelfTest` and `./scripts/check-manifests.ps1` passed locally and in native CI.
The source tests compare the PR tip with GitHub's integration commit and fast-forward between them when their trees match.
The disposable checkout uses a local upstream for this step. No test creates remote commits, tags, or downloadable apps.
The standard processing suite and the tests of the source-built executables are separate. No signed release is claimed.

## Preserved desktop references

The owner approved both native glass treatments. Windows 0.2.0 is the functional baseline.
The corrected installed Windows 0.2.8 is build `20261210-212010-4b8c3c2a` from `d2c3f8e`. Recovery is 0.2.7.
Historical private evidence under `artifacts/verification/owner-review` and `artifacts/verification/final-windows` includes
native contrast captures, installed checks, retention, update and profile preservation evidence. Keep it off GitHub.
Physical Windows Explorer/Desktop checks on 0.2.8 remain owner-deferred, **0/20**. Historical 0.2.4 passed 20/20.
Hosted keyboard tests and prior cancellation checks cannot substitute for that matrix. No repeat acceptance was requested.

The accepted Mac installation is 0.2.3 build 1796149906 from `4e59c19` in `~/Applications/Tabrilo.app`.
The retained 0.2.2 external-renderer recovery archive is from `3fcf7a2`. Preserve both archives and the prior engine.
Historical evidence under `artifacts/verification/macos/bundled/sealed` covers the M3 MacBook on macOS 26.6.2,
independent page decoding, installed migration and recovery, Finder ownership, cancellation and permission readback.
Existing desktop evidence applies to those installations. The new CI runs do not establish physical Finder or Explorer behavior,
privacy grants after a rebuild, mixed-scale displays, external clipboard replacement or VoiceOver.

## Next actions

1. Review the source-only change without merging or closing the other PRs.
2. Keep dependency updates separate. Review each new pin, license and lockfile, then repeat native source verification.
