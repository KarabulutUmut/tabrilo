# Tabrilo

Drag a file, tap a key, and drop it on the tool you want. Convert images, work with PDFs,
read QR codes and manage archives locally. The native Windows and macOS apps include
offline Word and PowerPoint conversion. Tabrilo is distributed as source and updated by hand.

<p align="center">
  <img src="docs/images/macos-convert-wheel.webp" width="460" alt="Tabrilo’s Convert wheel on macOS over a dragged PDF, offering JPG and PNG">
  <br><em>Convert a PDF to images on macOS</em>
</p>

## Quick start

Install [Git](https://git-scm.com/install/) and the tools for your platform.

- **Windows x64** · Windows 10 build 19041 or newer, [PowerShell 7 x64](https://learn.microsoft.com/en-us/powershell/scripting/install/install-powershell-on-windows)
  and the [Windows x64 .NET SDK 10.0.405](https://dotnet.microsoft.com/en-us/download/dotnet/10.0) on PATH.
  The exact SDK is pinned in [global.json](global.json).
- **Apple Silicon Mac** · macOS 15 or newer and full [Xcode](https://developer.apple.com/xcode/) with a macOS 15 or newer SDK.
  Open Xcode to finish setup. Select it in **Xcode → Settings → Locations → Command Line Tools**.
  Run Terminal natively on arm64.

Quit any running copy of Tabrilo. In a short, writable local path, clone once and enter the folder.
Keep this clone for updates. The build reads the Git revision, so a source ZIP won't work.

```sh
git clone https://github.com/KarabulutUmut/tabrilo.git
cd tabrilo
```

**Windows** · Build in PowerShell 7 and open the app on success.

```powershell
.\scripts\build-local.ps1 && .\artifacts\local\windows-x64\Tabrilo.exe
```

Reopen `artifacts\local\windows-x64\Tabrilo.exe` inside the clone. Moving or deleting the clone moves or deletes this app.

**Mac** · Build and install in Terminal, then open the app on success.

```sh
sh apps/macos/build.sh --install && open "$HOME/Applications/Tabrilo.app"
```

Reopen `~/Applications/Tabrilo.app` in Finder or Spotlight. Only the explicit install command writes there.
Neither build launches Home, registers login items or changes privacy settings. The launch commands above open Home.

## Use the wheel

Start dragging in Explorer or Finder. Tap a key and release it while holding the file.

| Key | Wheel |
| --- | --- |
| Shift | Convert to another format |
| Control | Tools for the selected files |
| Alt (Windows) or Option (Mac) | Actions such as Copy, Move and Share |

**PDF to images** · Drag a PDF, tap Shift, then release the mouse button on JPG or PNG.
Conversions save beside the original by default. Multiple page images go in a new sibling folder.
You can also drop files on Home. For DOCX and PPTX, choose PDF, PNG or JPG and check the fonts and pagination.

While holding the file, you can leave the wheel and return. Release on an enabled slice to choose.
Once the wheel owns the drag, releasing outside it, in the center or in a gap cancels the drop, even over a folder.
Escape cancels too. On Home, use **Actions wheel** (Windows) or **View → Open wheel** (Mac), arrows and Enter or Return.

On Mac, check **Settings → Integration** for gesture ownership. For global Finder gestures, grant Accessibility in
**System Settings → Privacy & Security**. Check Input Monitoring if prompted. macOS may ask again after a rebuild
because the app is signed locally. Home works without global gestures.

### Edit an image

Open a screenshot in **Crop**, adjust the frame and save a copy. Here the image is the wheel screenshot above.

<p align="center">
  <img src="docs/images/macos-crop-editor.webp" width="760" alt="Tabrilo’s Crop image editor on macOS framing the Convert wheel screenshot">
  <br><em>Crop a screenshot on macOS</em>
</p>

## Update manually

Finish or cancel jobs. Choose **Quit Tabrilo** in the Windows notification area or Mac menu bar.
Closing Home can leave Tabrilo running. Return to your existing clean clone on `main` and run the command for your platform.

**PowerShell 7 on Windows**

```powershell
git pull --ff-only && .\scripts\build-local.ps1
```

**Terminal on Apple Silicon Mac**

```sh
git pull --ff-only && sh apps/macos/build.sh --install
```

Stop if the pull or build fails. After success, reopen the same app as above.
The build stages a replacement, checks it and removes the verified old output on success.
Windows updates this clone. Mac updates the app in your Applications folder and removes a verified
development build from this clone. Other clones and unrelated apps are left alone.
Your preferences, shortcuts, favorites, history and login choice stay in your profile. Keep exports outside the clone.

## Downloads and space

Cloning, pulling and restoring dependencies need a connection. Processing works offline, even for the first
DOCX or PPTX export. You don't need Microsoft Office or a separate LibreOffice installation.

| Platform | Verified inputs | Approximate free space to allow |
| --- | --- | --- |
| [Windows](shared/dependencies.json) | Locked NuGet packages, qpdf and LibreOffice | 7 GB including a 1.88 GB app folder |
| [Mac](shared/macos-dependencies.json) | Sparkle, libarchive, libwebp, qpdf and LibreOffice | 4 GB including a 0.82 GB app |

Allow room for a second copy and temporary files during the build, plus the SDK or Xcode.
The clone caches downloads in `.tools` and, on Windows, `.nuget`.

## If a build stops

- For a failed pull, check `git status` and preserve local changes. Check the prerequisites after updating.
- For a busy app, quit fully and close files in its folder. For a failed checksum, set aside the named cache file
  and retry the build to download it again. Keep verification enabled.
- On Mac, let any active compilation finish, then rerun the same install command. It checks interrupted work,
  restores the committed app if needed and resumes verified cleanup before rebuilding.
  If it reports an unfamiliar or changed item, keep the app and `~/Applications/.tabrilo-install.noindex` intact.
  Back up both, including extended attributes. Inspect the named item before setting it aside or restoring it from backup.
- For an unrecognized app, restore its original receipt or move the entire app somewhere safe before installing afresh.
  For unfamiliar checkout output, inspect and set aside the whole `artifacts/local/windows-x64` or
  `artifacts/development.noindex/core` folder. Never discard changes to make a build pass.

## Contributing

Windows uses C# and WPF on .NET 10. Mac uses Swift and AppKit.
For Mac development only, `sh apps/macos/build.sh` builds `artifacts/development.noindex/core/Tabrilo.app` inside the clone.
Quit before switching copies as they share settings and gesture ownership. A plain Windows development build omits Office.
Keep dependency changes separate, review pins and licenses, and [refresh NuGet locks](scripts/refresh-locks.ps1) before a locked restore.
[Native checks and desktop evidence](STATUS.md) cover different parts of the workflow.

Tabrilo's original code is [MIT-licensed](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES.txt)
and the included upstream licenses in `licenses` on Windows or `Contents/Resources/licenses` on Mac.

[Product](PRODUCT.md) · [Architecture](ARCHITECTURE.md) · [UI system](UI_SYSTEM.md) · [Agent instructions](AGENTS.md)
