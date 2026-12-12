# Tabrilo

Build Tabrilo from source to work locally with images, PDFs, QR codes and archives.
Both native apps include offline Word and PowerPoint conversion. There are no public installers or automatic updates.

## Quick start

Install [Git](https://git-scm.com/install/) and the tools for your platform.

- **Windows x64** · Windows 10 build 19041 or newer, [PowerShell 7 x64](https://learn.microsoft.com/en-us/powershell/scripting/install/install-powershell-on-windows)
  and the [Windows x64 .NET SDK 10.0.405](https://dotnet.microsoft.com/en-us/download/dotnet/10.0) on PATH.
  The exact SDK is pinned in [global.json](global.json).
- **Apple Silicon** · macOS 15 or newer and full [Xcode](https://developer.apple.com/xcode/) with a macOS 15 or newer SDK.
  Open Xcode once to finish setup. Select it under **Xcode → Settings → Locations → Command Line Tools**.
  Run Terminal natively on arm64. The clean build was tested with Xcode 16.4.

Choose a short, writable local path where you can keep the clone. The build reads the Git commit, so use Git
instead of downloading a source ZIP. Quit any other Tabrilo copy first. Copies may share settings, history and wheel ownership.

```sh
git clone https://github.com/KarabulutUmut/tabrilo.git
cd tabrilo
```

**Windows** · In PowerShell 7, build and then open the app on success.

```powershell
.\scripts\build-local.ps1
```

```powershell
.\artifacts\local\windows-x64\Tabrilo.exe
```

**Mac** · In Terminal, build and then open the app on success.

```sh
sh apps/macos/build.sh
```

```sh
open artifacts/development.noindex/core/Tabrilo.app
```

The Mac folder name `core` is internal. It contains the complete app, signed locally with an ad hoc signature.
Neither build installs the app, opens Home, registers startup or changes privacy settings.
To quit, choose **Quit Tabrilo** from the Windows notification area or Mac menu bar.
Closing Home may leave Tabrilo running.

## Update later

1. Finish or cancel active jobs and quit Tabrilo. Return to the root of your clean clone on `main`.
2. Run `git pull --ff-only`. If it fails, stop and check `git status`. Keep your local changes safe.
3. After a successful pull, check for changed prerequisites and repeat the same build command above.
   Reopen the same path after the build succeeds.

This updates only the copy inside the clone. Tabrilo never pulls or runs new source in the background.
Moving the clone changes the launch path. Deleting it also deletes this build and its local caches.
Keep personal files and exports outside the clone. Settings and recent results live separately in the user profile.

## Downloads and space

Use a network connection for cloning, pulling and restoring build dependencies. Processing works offline,
including the first DOCX or PPTX export. You do not need Microsoft Office or a separate LibreOffice installation.

| Platform | Verified build inputs | Approximate space after building |
| --- | --- | --- |
| Windows | Locked NuGet packages, qpdf and LibreOffice | 3.6 GB for the checkout, including a 1.88 GB app folder |
| Mac | Sparkle framework and source, libarchive, libwebp, qpdf and LibreOffice | 1.18 GB for the checkout, including a 0.82 GB app |

Allow room for a second copy during rebuilds, plus temporary files, filesystem overhead and developer tools.
Plan for about 7 GB free on Windows and 4 GB on Mac, excluding the SDK or Xcode.
The build caches live in `.tools` and, on Windows, `.nuget`. Tool versions and checksums are in the
[Windows](shared/dependencies.json) and [Mac](shared/macos-dependencies.json) inventories.

## If a build stops

Keep the previous output intact. Quit Tabrilo fully, close files in its build folder and retry.
If an older error message mentions Setup or reinstalling, use the source build command to repair this copy.
If the helper reports an unfamiliar or changed output, inspect it and move the entire
`artifacts/local/windows-x64` or `artifacts/development.noindex/core` directory somewhere safe before rebuilding.
For a failed checksum, set aside the named cache file so the helper can download it again.
Keep verification enabled. A plain Windows development build omits the Office renderer.

## Working with files

Drop files on Home or start dragging in Explorer or Finder. Tap **Shift** for Convert, **Control** for Tools,
or **Alt** on Windows and **Option** on Mac for Actions. Release the key and drop on an enabled slice.
You can return to the wheel while still holding the file. Once the wheel owns the drag, releasing outside,
in the center or in a gap cancels it. Escape cancels too.

On Mac, see **Settings → Integration** for gesture ownership and permissions. Grant Accessibility in
**System Settings → Privacy & Security** for global Finder gestures. Check Input Monitoring there if prompted.
After moving or rebuilding the app you may need to review the grant. Home works without global gestures.

For keyboard use, select files on Home and choose **Actions wheel** on Windows or **View → Open wheel** on Mac.
Use arrows and Enter or Return. Choose PDF, PNG or JPG for DOCX and PPTX. Check fonts and pagination in the result.
Conversions save beside each original by default. Multiple page images go in a new sibling folder.
In Redact, draw and adjust opaque masks, then choose Save copy or Copy result. The original remains unchanged.

## Contributing

Windows uses C# and WPF on .NET 10. Mac uses Swift and AppKit.
Keep dependency changes separate. Review each new pin and license, refresh NuGet locks with
[refresh-locks.ps1](scripts/refresh-locks.ps1) and inspect the resulting content hashes before verifying a locked restore.
Native CI tests the [Windows](scripts/build-local.ps1) and [Mac](apps/macos/build.sh) build paths on disposable runners.
[STATUS.md](STATUS.md) distinguishes those checks from desktop acceptance.

Tabrilo's original code is [MIT-licensed](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES.txt)
and the included upstream licenses in `licenses` on Windows or `Contents/Resources/licenses` on Mac.

[Product](PRODUCT.md) · [Architecture](ARCHITECTURE.md) · [UI system](UI_SYSTEM.md) · [Agent instructions](AGENTS.md)
