# Tabrilo architecture

Windows 0.2.0 is the accepted baseline. STATUS.md records verification for each native implementation.
Changes that affect product scope, trust boundaries, paid services, or the dual-native approach require explicit approval.

## Core decisions

| Concern | Decision |
| --- | --- |
| Windows | C#, .NET 10 LTS, WPF, MVVM, native Windows APIs; initial x64 package |
| macOS | Swift + AppKit; native ImageIO/CoreGraphics/PDFKit where suitable; validate behavior rather than assuming parity |
| Sharing | Versioned data contracts, design tokens, synthetic fixtures, and acceptance expectations |
| Processing | Vetted libraries/tool adapters; no custom codec/parser/cryptographic implementation |
| Persistence | Small versioned local JSON stores; no server/database/account requirement |
| Windows updates | NetSparkleUpdater core with strict Ed25519 verification and WPF-integrated UI |
| Windows packaging | Per-user self-contained installer; NSIS is the initial packaging choice, subject to integration verification |
| Mac updates | Sparkle 2 with supported signature verification; independent platform feed |
| Release | GitHub-hosted artifacts and platform/architecture/channel-specific feeds; explicit release approval |
| Original code license | Standard MIT; independent Tabrilo copyright and third-party notices |

Do not add React, Electron, Tauri, Avalonia, a webview editor, or a custom Rust/C++ bridge.
If a selected dependency cannot satisfy a requirement, record evidence and choose a compatible vetted replacement without weakening safety.
Data contracts do not share executable C#/Swift implementations. Platform-specific changes may require corresponding work in both apps.

## Repository shape

```text
apps/windows/               # WPF application, processing/core modules, Windows adapters
apps/macos/                 # AppKit application and Mac adapters; separately verified
shared/contracts/           # commands, formats, settings schemas, errors, version policy
shared/design/              # canonical visual tokens and original vector assets
shared/dependencies.json    # actual pinned dependencies, origins, licenses, runtime assets
shared/acceptance.json      # expected feature/format cases; not a hand-maintained list of fake passes
tests/fixtures/             # small synthetic fixtures and deterministic generators
tests/windows/              # unit/integration/adversarial/native tests
tests/macos/                # equivalent Mac tests as implemented
scripts/                    # doctor, build, test, run, package, documentation and release checks
packaging/                  # installer definitions and platform packaging inputs
.github/workflows/          # low-privilege Windows validation and C# CodeQL
```

Legal LICENSE, THIRD_PARTY_NOTICES.txt, upstream license files, and machine-readable configuration are separate requirements.
Ignore build output, dependency caches, temporary exports, local settings, keys, diagnostics, and large test artifacts.
Commit small necessary original icons/fixtures; do not commit downloaded runtimes or opaque generated app packages.

## Windows module boundaries

Use a modest solution with clear dependencies; projects can be combined where their responsibilities remain clear:
- Core: operation requests/results, capability rules, jobs, settings models, and export transaction logic; no WPF types.
- Processing: image/PDF/archive/QR adapters and external-tool orchestration, behind testable interfaces.
- Windows: WPF views/view-models, clipboard/file dialogs, OLE drag/drop, native overlay, tray, and shortcut registration.
- Tests: independent unit, integration, adversarial, and interactive desktop suites.

Prefer CommunityToolkit.Mvvm or equivalent small reviewed helpers instead of inventing a large application framework.
Views invoke semantic commands. Engines receive typed requests and cancellation, not UI controls or user shell commands.
No giant MainWindow; no service-per-button abstraction or speculative plugin marketplace.
Mac modules mirror responsibilities and semantic outcomes without translating Windows UI code line by line.

## Contracts and parity

Version JSON schemas for commands, accepted file selections, supported formats, settings, output naming, errors, and design tokens.
Generate/load platform-specific representations and validate against schemas in CI; do not hand-copy divergent constants.
Keep requested capabilities separate from observed support/test evidence. Missing implementations stay visible as blockers.
Shared acceptance cases compare decoded content, page geometry, expected pixels, and safety properties, not byte-identical exports.
Shortcuts reference semantic command IDs and scopes. Translate primary modifiers to Ctrl/Command at the platform boundary.
Use independent platform build counters and explicitly mapped display/package versions; do not conflate GitHub's latest release with a feed.

## Dependency selection

Inspect primary documentation and exact license terms before implementation; pin versions, lockfiles, and asset checksums.
Record purpose, platform/architecture, source, version, license, notices, redistribution obligations, and known capability limits.
Prefer maintained permissive/native dependencies; do not silently choose paid SDKs or AGPL/GPL application obligations.
Assess transitive/native codec terms too; do not assume a wrapper's license covers bundled binaries or patent questions.
PDF manipulation/rendering, HEIC/WebP support, QR decoding, RAR, and metadata inspection need explicit acceptance fixtures.
Windows uses qpdf 12.4.3 for inspection and full rewrites, Windows.Data.Pdf for bounded page rendering,
and MIT-licensed PDFsharp 6.2.4 for image PDFs. PDFsharp 6.5.0 required licensing at runtime.
Magick.NET runs with a raster coder allowlist and denies external delegates.
The bundled native codecs' LGPL redistribution requirements remain a release dependency.
Do not assume any one PDF library preserves every document structure or provides every image-compression mode.
Bundle required redistributable runtimes in release packages. Downloads, if genuinely unavoidable, need explicit reviewed setup and integrity checks.
Use absolute trusted executable paths, argument arrays, timeouts, output limits, and process-tree cancellation; no shell interpolation.
Separate external parser workers where practical. Do not claim an in-process decoder or ordinary child process is a sandbox.

## Job and export pipeline

Input validation -> capability check -> queued operation -> private working data -> output validation -> final publication.
Use bounded concurrency, memory/pixel/page limits, timeouts where appropriate, and cancellable progress.
Read large inputs incrementally; do not load every PDF page or image into memory at once.
Reserve unique output names. For file publication, stage on the destination volume and rename without overwriting a user file.
A batch may publish successful individual items, but must identify failures/cancellations; archive extraction is all-or-nothing.
Temporary directories need app ownership markers and bounded cleanup that never traverses links or deletes arbitrary user paths.
Crashes/cancellation must not masquerade as completed output. Originals remain read-only to normal operations.

## Privacy and parser trust boundaries

All inputs and embedded metadata are untrusted. File extensions are hints, not sufficient validation.
Image redaction creates new pixels and an allowlisted output; JPEG/PNG and clipboard paths must share the verified result.
Preview, orientation, crop, redaction, and export use one coordinate model; test transforms explicitly.
Normalize color deliberately; metadata privacy must not silently corrupt normal visual interpretation.
PDF rendering disables scripts/actions/network resources. Rewriting properties must remove old metadata revisions.
For PDF preservation limits, reject or clearly request consent rather than silently flattening or losing content.
Archive writers enforce containment at filesystem access time, reject links/special paths, and measure streamed output bytes.
Windows creates each extraction entry relative to its owned directory handle and renames the held root.
Rollback removes entries by handle. After sealing, it checks parent identities, file IDs and namespace changes first.
Treat QR results as text until an explicit allowed-link action is confirmed.
Never log passwords, raw document contents, QR secrets, images, or private signing material.
Diagnostics should use redacted/relative paths where possible, bounded rotation, and no automatic upload.

## Local state

Windows settings/history: user-scoped LocalApplicationData/Tabrilo; keep this separate from the install directory.
macOS settings/history: user-scoped Application Support/Tabrilo or native equivalent; separate caches from durable preferences.
Keep versioned JSON preferences and at most 50 recent result references; use atomic writes and validated migration defaults.
Malformed settings must not crash startup; preserve an app-owned recovery copy and reset invalid fields safely.
Do not persist passwords, unredacted editor snapshots, automatic clipboard captures, or telemetry identifiers.
Uninstall preserves preferences by default unless the user explicitly requests deletion. Never remove exported user files.

## Native integrations

The wheel requires real global file-drag activation plus normal in-app drag/drop and a keyboard equivalent.
Windows: use native/OLE drag payloads and a suitable overlay; do not infer dragged files by stealing the clipboard.
Do not inject DLLs into Explorer, install privileged drivers, or require administrator rights for normal interaction.
Hook only the input needed for the explicit gesture; release resources on exit, failure, or permission denial.
Windows observes button edges from Explorer and scopes key observation to the held gesture.
Acquiring shell file data adds nonactivating OLE rejection windows behind the wheel across physical monitors.
A provisional OLE target obtains real CF_HDROP before revealing the wheel. Its physical release and
OLE Drop must agree on a sector. Cancelled sessions reject late notifications. AppKit uses dragging
sequence numbers and native pasteboard file URLs. A native rejecting destination covers each Mac screen during an acquired drag.
Test screen bounds, negative coordinates, mixed DPI, monitors, interrupted drags, focus, and normal drag behavior.
macOS: request only permissions actually needed and explain their purpose; denial keeps basic in-app functionality usable.
Graceful fallback does not count as verification of an unavailable global wheel feature.

## Windows build and support policy

Inspect the actual Windows version, SDK, shell, Git state, and available interactive desktop before work.
Use .NET 10 LTS with an exact SDK pin and supported patch update policy; validate current OS/library requirements.
Do not claim all Windows 10 editions are vendor-supported merely because a build runs on one machine.
If Codex runs in WSL, invoke native Windows tools for WPF and record any inability to execute interactive tests.
Avoid trimming/AOT for WPF or native wrappers unless explicitly validated. Use a self-contained x64 release payload.
Keep the app functional without the developer SDK or ad hoc dependencies inherited from the developer's PATH.
The Windows installer is per-user with no routine elevation, supports upgrades/uninstall, and keeps data outside installation.
Each version registers its own SHA-256 receipt for its component selection, directory names and file digests.
Setup checks staged content before publication and can repair missing entries from an identical package.
Setup runs the staged self-check, registers the new version and keeps one receipt-verified predecessor.
Pruning requires a registered uninstaller hash and an unchanged, unlinked tree with no extra entries. An interruption leaves evidence.
Uninstall retains modified and unrelated files. Multiple receiptless legacy versions require manual reconciliation.
The Office child suppresses Python bytecode writes into its installation. Owner preferences and exports live outside version folders.

## Update trust and release pipeline

NetSparkle Strict verifies the detached appcast. Bouncy Castle verifies its standard Ed25519 installer signature over a read-only file mapping to bound private memory.
The signed enclosure binds Windows x64, channel, edition, minimum OS, version, length and SHA-256.
Setup must also match the expected product, embedded edition and version under a read lock.
The embedded capability contract bounds a download to 1 GiB, connection to 30 seconds, stalled reads to
90 seconds and the transfer to two hours. Reserve four installer lengths plus 256 MiB for download and staging.
Startup and daily checks share one opt-in. Manual and automatic checks require download/install consent and idle installation.
Full Setup retains the Office identifier. Legacy Core requires a newer manual installer. Only isolated builds can use local fixture feeds.
Production preparation checks an approved clean commit, stable identity, material gates, trust anchor and publisher signing.

Mac promotion validates the canonical receipt, nested signatures and prior executable, then exchanges ~/Applications/Tabrilo.app on the same volume.
Local rehearsals use a unique bundle identity, a signed loopback feed and ephemeral trust. Regular review builds have no feed.
The sandboxed background worker verifies its sealed LibreOffice.bundle before launching the upstream CLI through its own background-only entry point.
The configured stable updater accepts the project Pages appcast and versioned arm64 ZIPs in KarabulutUmut/tabrilo Releases.
After consent, the pinned Sparkle download service allows one HTTPS redirect from the release URL to that repository’s asset storage.
A daily Sparkle check and a startup check share the opt-in preference. Replacement waits for active jobs.

Windows PR CI builds and inspects a full unsigned installer. Stable delivery pins the Pages feed, versioned GitHub asset and one repository storage hop.
Public preparation requires a protected draft workflow on an approved commit, one signed asset per platform, and a download-back verification of each asset and installed update.
The Windows helper signs and timestamps locally. Production automation, feeds and keys await separate approval.
Windows pins the cache directory and gives each transfer a kernel delete-on-close handle through verification and consent.
For Setup launch it records the file ID, size and digest in HKCU, then exchanges the delete handle for a read lock.
Recovery exclusively opens the recorded regular file, verifies its identity and hash and deletes by handle. Ambiguous files remain.
Unsigned package previews carry no production authority. Seal final signed native outputs with their signed verification records
and bound upgrade/export receipts. Protected draft validation independently checks the feeds, package signatures and approved manifest digest.
Use minimal job permissions, verified full-SHA action pins and no PR-accessible signing secrets.
Never run untrusted contributor code in a privileged pull_request_target/signing job. Do not attach secrets to ordinary CI artifacts.
Review qpdf, NSIS, SDK/runtime and actionlint updates separately using their
pinned origins, digests and license terms in the dependency inventory.

## Apple and publisher signing

No paid Apple membership initially. Build/sign ad hoc as required without representing the app as notarized or Developer ID-signed.
Use Sparkle's documented setup for the selected signing/build configuration, including framework loading and helper requirements.
Do not weaken OS security globally or remove quarantine programmatically as an installation strategy.
Document truthful first-launch limitations after testing on a Mac; managed devices may not permit an exception.
Apple/Windows publisher signing and cryptographic updater authenticity are separate concerns.
For public distribution, approve a publisher route and source/material delivery, configure production feed trust, test installed updates, then authorize publication.

## Windows invocation and jobs

The command coordinator snapshots semantic ID, input paths and clipboard origin,
invocation origin, options, destination policy, and cancellation on dispatch.
Home, the keyboard wheel, and Explorer use the same coordinator. Only explicit
choices, editor interactions, and OS clipboard work use the WPF dispatcher.
The quick operation implementations and image processing run on background tasks.

Compact nonactivating feedback exposes cancellation and completion. A bounded Jobs window
opens on request. History persists published paths only. An explicit Move uses native file operations.
Input editors own cancellable, debounced result previews. A newer request
cancels older work, and Save and Copy consume current validated output.

Separate exports default to their source directories. Combined output across
different source folders and first-use clipboard exports require an explicit
destination. A configured destination is checked before the job writes.
Destination checks do not replace validation or atomic publication in processing.

## Page assembly and Office layout

Page assembly holds read leases and caches qpdf inspection per source for grouped Split.
qpdf copies page content and annotations to a new document. A second structural pass maps local
destinations onto retained page objects, disables removed targets, and rebuilds flat page bookmarks.
The page editor discloses omitted document-level structures. Rewrites refuse signed and protected input.
Forms, active actions, embedded files and unsupported layers have separate page-assembly guards.
Windows.Data.Pdf renders through IPdfRendererNative to an application-owned Direct3D surface using Vortice bindings.
The background worker checks cancellation between bounded tiles and releases its device before returning, including on WARP.

Windows renders static DOCX/PPTX through a local LibreOffice profile with disabled macros and
active content. The bounded worker rejects linked external resources, validates qpdf output and
opens it with Windows.Data.Pdf. Setup includes the verified MSI image and upstream notices. The app verifies the private launcher and worker.
Editable PDF-to-DOCX/PPTX needs a reconstruction engine and layout acceptance.

## Validation and operations

Keep unit/integration, adversarial, native-UI, and installed-update evidence distinguishable.
Use synthetic fixtures and independent inspectors. Track unavailable tests as skipped/blocked, never passed.
Mac CI extracts the full package, exercises offline Office conversion and checks missing and invalid renderers. Legacy packages serve as migration fixtures. Windows checks and installed rehearsals retain their own runners.
Build artifacts, screenshots, and logs are ignored locally or bounded CI artifacts; STATUS.md links the current evidence.

## Primary implementation references

- Codex repository guidance: https://developers.openai.com/codex/guides/agents-md
- Windows/.NET: https://learn.microsoft.com/en-us/dotnet/core/install/windows
- Archive safety: https://learn.microsoft.com/en-us/dotnet/standard/io/zip-tar-best-practices
- NetSparkle: https://github.com/NetSparkleUpdater/NetSparkle
- Sparkle: https://sparkle-project.org/documentation/
- qpdf: https://qpdf.readthedocs.io/en/stable/cli.html
- GitHub workflow security: https://docs.github.com/en/actions/reference/security/secure-use
- Apple first launch: https://support.apple.com/en-us/102445

These references are implementation guidance, not evidence that Tabrilo has been tested or audited.
