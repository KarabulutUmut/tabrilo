# Tabrilo status

## Source-only distribution

[README](README.md) owns everyday setup, launch and manual updates. The previous source-only workflow
landed in [PR #16](https://github.com/KarabulutUmut/tabrilo/pull/16) at `536383f`.
This change adds explicit per-user Mac installation and keeps checkout-only builds available for development.
The Windows payload path, both native interfaces, pinned dependencies, renderer and closed release gates are unchanged.
No public bundles, active feeds, startup registration or profile migration are part of the build.

## Mac installation evidence

Verified with evidence on Apple Silicon, macOS 26.6.2, Xcode 27.3 and system Python 3.9.6.
Local logs under ignored `artifacts/source-install-check/` are separate from CI. All installation exercises use disposable homes.
A clean public clone with a local review upstream built `f548e8e` using `sh apps/macos/build.sh --install` twice.
Both runs exited 0 with one signed app and no checkout app or staged predecessor (`initial.log`, `repeat.log`).
`sh apps/macos/build.sh` exited 0 and left the installation receipt unchanged (`developer.log`).
`/usr/bin/python3 -B tests/macos/test_source_install.py -v` exited 0 at `2da0050` with 15 cases (`transaction.log`).
These use small fixtures with the native exchange and locks. They cover adoption, missing and altered proof,
concurrent access, redirected paths, changes during compilation, interrupted publication and rollback failures.
Full bundle checks use nested signature verification and the bundled renderer independently of these fixtures.

## Native CI

See the [Mac workflow](https://github.com/KarabulutUmut/tabrilo/actions/workflows/macos.yml)
and [Windows workflow](https://github.com/KarabulutUmut/tabrilo/actions/workflows/windows.yml) for results by revision.
The hosted `./scripts/test-source.ps1` jobs use clean GitHub clones. A disposable upstream lets a PR fast-forward
from its head to GitHub's distinct integration commit when the trees match. No remote commits are created by the tests.
The jobs exercise initial and repeat builds, refuse changed outputs and damaged dependencies, and test the resulting apps.
The Mac job also checks checkout isolation and cleanup, launches the installed path, tests live replacement refusal
and runs `--self-check` and `--office-check`. The Windows job exercises an executable lock and native Home conversions.
Their temporary outputs stay on the runners. See each PR's checks for final exit statuses and logs.

## Prior Windows verification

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

The previous source checks passed on [Windows](https://github.com/KarabulutUmut/tabrilo/actions/runs/49003718594)
and [macOS](https://github.com/KarabulutUmut/tabrilo/actions/runs/49003718533) at `6de4b10`.
Those earlier Mac results cover the checkout-only workflow.

## Preserved desktop references

The owner approved both native glass treatments. Windows 0.2.0 is the functional baseline.
The corrected installed Windows 0.2.8 is build `20261210-212010-4b8c3c2a` from `d2c3f8e`. Recovery is 0.2.7.
Historical private evidence under `artifacts/verification/owner-review` and `artifacts/verification/final-windows` includes
native contrast captures, installed checks, retention, update and profile preservation evidence. Keep it off GitHub.
Physical Windows Explorer/Desktop checks on 0.2.8 remain owner-deferred, **0/20**. Historical 0.2.4 passed 20/20.
Hosted keyboard tests and prior cancellation checks cannot substitute for that matrix. No repeat acceptance was requested.

The historical Mac desktop reference is 0.2.3 build 1796149906 from `4e59c19`.
Historical evidence under `artifacts/verification/macos/bundled/sealed` covers the M3 MacBook on macOS 26.6.2,
independent page decoding, installed migration and recovery, Finder ownership, cancellation and permission readback.
Existing desktop evidence applies to those installations. The new CI runs do not establish physical Finder or Explorer behavior,
privacy grants after a rebuild, mixed-scale displays, external clipboard replacement or VoiceOver.

## Next actions

1. Review the installation change and its native PR checks before integration.
2. After integration verify the documented update on an existing Mac installation, including preferences,
   launch path, Finder ownership, cancellation and an adjacent JPEG. Keep any unresolved recovery state intact.
3. Keep dependency updates separate. Review each new pin, license and lockfile, then repeat native source verification.
