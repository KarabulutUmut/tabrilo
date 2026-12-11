# Tabrilo

**Drag a file in Explorer or Finder.** Tap **Shift** to convert, **Control** for tools, or **Alt** on Windows and **Option** on Mac for actions.
Release the key, then drop on an enabled slice. Move back before releasing to change your choice.
The center, a gap, an outside drop or Escape cancels an acquired drag. Only **Move** changes the source location.

Tabrilo handles images, PDFs, QR codes and archives locally. Word and PowerPoint conversion is included and works offline.
Drop DOCX or PPTX on PDF, PNG or JPG. New files go beside the originals by default.

## First use

No public download is available. The planned 0.3.0 packages are one per platform.

| System | Installation |
| --- | --- |
| Windows 10 build 19041+ · x64 | Run the verified Setup as your user, then open Tabrilo from Start. |
| macOS 15+ · Apple Silicon | Expand the verified ZIP, move Tabrilo.app to ~/Applications and open it. Grant Accessibility for global Finder gestures. |

Keep a verified predecessor and back up your profile before upgrading. Quit Tabrilo from the tray or menu bar before switching builds.
For temporary recovery, open the retained Windows executable or restore the previous verified Mac app.
Review builds have no production feed. The first production-configured installation will be manual.
See [STATUS.md](STATUS.md) for what has been tested. The Windows app uses .NET 10 and WPF. The Mac app uses Swift and AppKit.

## Windows development

Run from the repository root in native PowerShell 7. Install the Windows x64
.NET SDK version in [global.json](global.json) on PATH, or extract the
matching SDK archive into `.tools/dotnet`. The Microsoft archive URL and
SHA-512 digest are in [shared/dependencies.json](shared/dependencies.json).

```powershell
.\scripts\restore-tools.ps1 -Validation
.\scripts\doctor.ps1
.\scripts\check-manifests.ps1
.\scripts\test.ps1 -Configuration Release
.\scripts\run.ps1 -Configuration Release
```

The test script runs the documentation budget self-test and builds in locked
NuGet mode. Tool restore verifies qpdf and actionlint before extraction. The
archive copies and NuGet packages are cached under `.tools` and `.nuget`.
For a build without tests, run `.\scripts\build.ps1 -Configuration Release`
after restoring tools.

After reviewing a dependency bump in a clean worktree, run
`.\scripts\refresh-locks.ps1` using the pinned SDK. Review the versions and
content hashes in every changed `packages.lock.json`, then verify the
committed changes with a locked restore in a clean checkout. CI uses locked
restore for the Windows build.

Build the standard Windows x64 installer with the verified offline converter included.

```powershell
.\scripts\restore-tools.ps1 -Installer -Office
.\scripts\package.ps1 -Configuration Release
```

Setup and its checksum are printed under `artifacts/package/local`. Add `-PayloadOnly` for a runnable folder.
`-DevelopmentCore -PayloadOnly` produces a developer test payload that cannot pass release preparation.

The Release suite writes evidence under `artifacts/tests`. Run `.\scripts\test-desktop.ps1` on a Windows desktop.
Run `.\scripts\test-installer.ps1` for repair, conflict and uninstall checks.
Run `.\scripts\rehearse-update.ps1` for the installed full-to-full update with an isolated key and feed.
Set `TABRILO_TEST_UPDATE_UI=1` on an interactive test desktop to exercise both consent dialogs and relaunch.
Use `.\scripts\test-legacy-migration.ps1 -LegacyInstaller $legacy` with a retained 0.2.0 isolated predecessor.

## Working with files

Ctrl+Space opens the Windows keyboard wheel for Home’s selection. Use arrows and Enter.
On Mac, select files on Home and choose **Open wheel**. Use arrows and Return.
Closing Home keeps the app running when background mode is enabled.

Conversions write beside each source. JPG uses a white background and quality
88 by default. PDF pages render at 150 DPI. Multiple pages or split parts go
into a new sibling folder. Combined images use full-path order and ask for
a destination when their parents differ. Jobs is available on request.

In Redact, drag to draw a mask, drag the mask to move it, or drag a corner to
resize it. Use Delete to remove the selected region. Copy result processes the
current edits. Paste into another program and compare it with the lossless PNG
from Save copy. Development builds show their version and commit in the title.

## Distribution and updates

The Windows installer stages each version under the current user's Programs
folder. Settings and history live in LocalAppData outside that folder.
A healthy upgrade retains one verified previous version. The installer leaves unrecognized contents for inspection.
After quitting Tabrilo, use the retained executable for temporary recovery. Use the Start shortcut to return to the active build.
Rerun the identical installer to repair missing files. Setup rejects conflicting bits at the same version.
Install the newer full Setup explicitly over legacy Core or Office. There is one shortcut and one uninstall entry.
The internal Office compatibility identifier is preserved in signed updates. Legacy Core requires a manual transition.
Review builds identify the version, channel and source revision and have no configured update feed.

Pass the absolute Setup path to `.\scripts\prepare-release.ps1 -Installer $setup` to validate the payload receipt,
checksum, installer identity and packaged self-check. It writes a local promotion manifest and adjacent `review.json`.
Material dispositions in `packaging/materials.json`, publisher signing and production update trust gate public distribution.
Run `.\scripts\restore-office-materials.ps1 -External` for the pinned LibreOffice source and external build inputs.
Use `.\scripts\inspect-office-materials.ps1 -OfficeDirectory $officeDirectory` on the payload's `tools/office` folder
to reconcile its files with the upstream MSI and index the bundled license sections.
Run `./scripts/restore-mac-office-materials.ps1` and `./scripts/restore-codec-materials.ps1` to stage the pinned source archives.
Run `./scripts/restore-mac-native-materials.ps1` for the pinned Mac libraries, updater source, redirect header and patches.
From the manual Windows CI workflow, select the coordinated option to build both native packages and collect the unpublished preview.
The candidate-preview artifact contains checksums, both feed previews and the candidate manifest. Production signing remains disabled.
The native artifacts retain synthetic export hashes, file inventories and test feeds signed with disposable keys.
Use `python -I scripts/native-evidence.py verify receipts` with both rehearsal directories under `receipts`.
From a clean checkout after restoring all source caches, run
`python -I scripts/index-materials.py <fresh-output> <commit> <codec-relink-result/verification.json>`.
This stages two matching source volumes. Keep the public release disabled pending separate owner approval.
On the release verification host, use Python 3.11+ with cryptography for the offline Ed25519 checks.
Run `python -I tests/maintenance/test_release.py` and `python -I tests/maintenance/test_audit.py` without network access.
Review NSIS against its official release, compiler and stub licenses. Review actionlint against the upstream release and checksum.
Update the native pins, restore the verified tools, then exercise the fixture installer and workflow linter before accepting either bump.
On a VS 2026 x64 C++ build machine, `.\scripts\relink-magick.ps1` rebuilds the HEIC delegate and verifies a decode.

## macOS build

Build on Apple Silicon with Xcode, a macOS 15 or newer SDK and internet access for the pinned build inputs. Review packages run offline.

```sh
sh apps/macos/build.sh
sh apps/macos/test-file-operations.sh --cross-volume
sh apps/macos/package.sh
sh apps/macos/install-review.sh "$PWD/artifacts/package/macos/$(git rev-parse HEAD)/core"
open "$HOME/Applications/Tabrilo.app"
```

Package a clean commit. Keep its inspected arm64 ZIP and receipt for promotion. To roll back, promote the retained predecessor.
The app includes the signed LibreOffice renderer. DOCX and PPTX export to PDF, PNG and JPG offline on first use.
Settings → Integration shows renderer health and component notices. Only a conversion starts the sandboxed renderer.

The default wheel shortcut is Command-Shift-Space. Settings → Shortcuts changes app/editor bindings and the three mode keys.
Settings → Integration shows Finder permission and gesture ownership. Grant Accessibility if you want global Finder gestures.
Open ~/Applications/Tabrilo.app for daily use. Outputs remain beside originals by default.
Copy Path separates exact Unicode paths with a newline. Recent results stores up to 50 published references.
Choose **Quit Tabrilo** to exit. Closing Home keeps the menu-bar app running when background mode is enabled.
Regular packages have an unconfigured update channel. See [STATUS.md](STATUS.md) for installed rehearsal and desktop evidence.

## Licensing and specification

Tabrilo's original code is [MIT-licensed](LICENSE). Bundled components retain
their individual terms. See [THIRD_PARTY_NOTICES.txt](THIRD_PARTY_NOTICES.txt)
and the package's licenses directory.

[PRODUCT.md](PRODUCT.md) defines scope and safety behavior.
[ARCHITECTURE.md](ARCHITECTURE.md) defines implementation and release boundaries.
[UI_SYSTEM.md](UI_SYSTEM.md) describes the native experience.
[AGENTS.md](AGENTS.md) governs repository work and documentation limits.
