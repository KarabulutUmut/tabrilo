<# Disposable native Actions runners only. No package or profile leaves the runner. #>
$ErrorActionPreference = 'Stop'
$PSNativeCommandUseErrorActionPreference = $true
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'These tests launch Home and require a fresh GitHub-hosted desktop.'
}
$workspace = $env:GITHUB_WORKSPACE
$integration = git -C $workspace rev-parse HEAD
git -C $workspace branch ci-snapshot HEAD
Set-Location $env:RUNNER_TEMP
git clone https://github.com/KarabulutUmut/tabrilo.git
Set-Location tabrilo
# Pull only the exact integration commit supplied by checkout. Never push to either remote.
git remote add integration $workspace
git fetch integration ci-snapshot
$first = $integration
if ($env:FROM_REVISION) {
    if (!$IsMacOS -or $env:FROM_REVISION -cnotmatch '^[a-f0-9]{40}$') { throw 'Expected a full Mac ancestor SHA.' }
    $first = $env:FROM_REVISION
    git merge-base --is-ancestor $first $integration
    if (!(git diff --name-only $first $integration)) { throw 'Migration requires different source trees.' }
} elseif ($env:PR_HEAD) {
    $changed = git diff --name-only $env:PR_HEAD $integration
    if (!$changed) { $first = $env:PR_HEAD }
}
git switch -c source-ci --no-track $first
git branch --set-upstream-to=integration/ci-snapshot
if ((git status --porcelain --ignored)) { throw 'Expected an empty build cache and clean sources.' }

if ($IsWindows) {
    $parent = "$PWD/artifacts/local"
    $target = "$parent/windows-x64"
    $binary = "$target/Tabrilo.exe"
    $cache = "$PWD/.tools/qpdf-12.4.3.zip"
    dotnet --version
} else {
    $parent = "$HOME/Applications"
    $target = "$parent/Tabrilo.app"
    $state = "$parent/.tabrilo-install.noindex"
    $binary = "$target/Contents/MacOS/Tabrilo"
    $pin = (Get-Content -Raw shared/macos-dependencies.json | ConvertFrom-Json).assets.qpdf
    $cache = "$PWD/.tools/macos/qpdf/qpdf-$($pin.version).zip"
    sw_vers
    uname -m
}
$marker = if ($IsWindows) { "$target/.tabrilo-source.sha256" } else { "$state/receipt.json" }
$PSVersionTable.PSVersion
git --version
function Measure-Tree([string] $Folder) {
    $total = 0L
    foreach ($file in (Get-ChildItem -LiteralPath $Folder -Force -Recurse -File)) {
        if (!$file.LinkType) { $total += $file.Length }
    }
    return $total
}
function Assert-OneOutput {
    if ($IsWindows) {
        if (@(Get-ChildItem -LiteralPath $parent -Force).Count -ne 1) { throw 'Unexpected Windows outputs.' }
    } elseif (@(Get-ChildItem -LiteralPath $state -Force).Count -ne 1 -or
              !(Test-Path -LiteralPath $marker -PathType Leaf) -or
              @(Get-ChildItem -LiteralPath artifacts/development.noindex -Force).Count -or
              (Get-Content -Raw -LiteralPath $marker | ConvertFrom-Json).spare) {
        throw 'Unexpected Mac build, journal or staging output.'
    }
}
function Assert-SourceNotices {
    $licenses = if ($IsWindows) { "$target/licenses" } else { "$target/Contents/Resources/licenses" }
    if ((Get-FileHash "$licenses/THIRD_PARTY_NOTICES.txt").Hash -cne (Get-FileHash THIRD_PARTY_NOTICES.txt).Hash) {
        throw 'The installed third-party notices differ from the source.'
    }
    if ($IsWindows) {
        if ((Get-FileHash "$licenses/materials.json").Hash -cne (Get-FileHash packaging/materials.json).Hash) {
            throw 'The installed component manifest differs from the source.'
        }
        $materials = Get-Content -Raw packaging/materials.json | ConvertFrom-Json -AsHashtable
        $notices = Get-Content -Raw THIRD_PARTY_NOTICES.txt
        $files = @($materials.components.runtime.exceptions.Values | ForEach-Object { $_ } | Sort-Object -Unique)
        if ($files.Count -ne 6) { throw 'Review the six Windows runtime license exceptions.' }
        foreach ($file in $files) {
            if (!(Test-Path -LiteralPath "$target/$file" -PathType Leaf) -or !$notices.Contains($file)) {
                throw "Missing runtime file or notice for $file."
            }
        }
    }
}
function Assert-NoUpdater {
    $retired = 'sparkle|bouncycastle|chaos\.nacl|appcast|^Updater\.app$|^PayloadReceipt\.exe$|-Setup\.exe$'
    $extra = Get-ChildItem -LiteralPath $target -Force -Recurse | Where-Object Name -Match $retired
    if ($extra) { throw "Unexpected updater files: $extra" }
    if ($IsWindows) {
        $app = [Reflection.Assembly]::Load([IO.File]::ReadAllBytes("$target/Tabrilo.dll"))
        $names = $app.GetManifestResourceNames()
        if ('Tabrilo.WheelIcons.json' -notin $names -or 'Tabrilo.Updates.json' -in $names -or
            ($app.GetReferencedAssemblies().Name -match $retired) -or
            (Select-String -Pattern $retired -Path "$target/Tabrilo.deps.json","$target/licenses/components.json",
                'apps/windows/Tabrilo.Windows/packages.lock.json')) { throw 'Stale dependency or embedded resource.' }
    } else {
        $info = plutil -convert json -o - "$target/Contents/Info.plist" | ConvertFrom-Json -AsHashtable
        if (($info.Keys -cmatch '^SU') -or ((otool -L $binary) -match $retired) -or
            (Select-String -Pattern $retired -LiteralPath "$target/Contents/Resources/macos-dependencies.json")) {
            throw 'Unexpected updater linkage, configuration or manifest entry.'
        }
    }
    Write-Host 'PASS no updater files, dependencies or configuration.'
}
function Test-LocalBuild([string] $Phase) {
    if ((git status --porcelain)) { throw 'Expected a clean checkout.' }
    $revision = if ($Phase -eq 'fast-forward') { $integration } else { git rev-parse HEAD }
    if ($IsWindows) {
        if ($Phase -eq 'fast-forward') {
            git pull --ff-only && .\scripts\build-local.ps1
        } else { .\scripts\build-local.ps1 }
        if ($LASTEXITCODE) { throw "Windows build failed at $Phase." }
        $id = Get-Content -Raw -LiteralPath "$target/package-identity.json" | ConvertFrom-Json
        if ($id.sourceCommit -ne $revision -or $id.channel -ne 'local' -or $id.flavor -ne 'office') {
            throw 'Unexpected Windows build identity.'
        }
        $check = Start-Process $binary -ArgumentList '--self-check' -WindowStyle Hidden -Wait -PassThru
        if ($check.ExitCode) { throw 'Published self-check failed.' }
    } else {
        if ($Phase -eq 'fast-forward') {
            git pull --ff-only && sh apps/macos/build.sh --install
        } else { sh apps/macos/build.sh --install }
        $source = plutil -extract TabriloSourceRevision raw -o - "$target/Contents/Info.plist"
        if ($source -ne $revision) { throw 'Unexpected Mac build identity.' }
        codesign --verify --strict --deep $target
        $current = (Get-Content -Raw -LiteralPath $marker | ConvertFrom-Json).current
        if ($current.source -cne $revision -or $current.executable -ne (Get-FileHash $binary).Hash -or
            $current.inventory -cnotmatch '^[a-f0-9]{64}$') { throw 'Invalid installed Mac receipt.' }
    }
    if ($Phase -eq 'legacy') {
        $expected = (Get-Content -Raw shared/macos-dependencies.json | ConvertFrom-Json).assets.sparkle
        if ($expected) {
            $framework = "$target/Contents/Frameworks/Sparkle.framework/Versions/B/Resources/Info.plist"
            $version = plutil -extract CFBundleShortVersionString raw -o - $framework
            if ($version -cne $expected.version -or !((otool -L $binary) -match 'Sparkle.framework')) {
                throw 'Expected the original linked framework.'
            }
            Write-Host "Verified legacy Sparkle $version and receipt inventory=$($current.inventory)"
        }
    } else { Assert-NoUpdater }
    Assert-SourceNotices
    Assert-OneOutput
    if ((git rev-parse HEAD) -ne $revision -or !(Test-Path -LiteralPath $binary -PathType Leaf) -or (Test-Path artifacts/package)) {
        throw 'Missing app or retained staging/package output.'
    }
    $size = Measure-Tree $target
    $all = Measure-Tree $PWD
    Write-Host "$Phase revision=$revision outputBytes=$size checkoutBytes=$all"
    if ($Phase -in 'initial','legacy') { $script:baseline = $all }
    if ($all -gt $script:baseline + 128MB) { throw 'Unexpected checkout growth on rebuild.' }
}
function Assert-BuildRefused([string] $Reason) {
    $PSNativeCommandUseErrorActionPreference = $false
    $log = if ($IsWindows) { pwsh -NoProfile -File scripts/build-local.ps1 2>&1 }
           else { sh apps/macos/build.sh --install 2>&1 }
    if (!$LASTEXITCODE) { throw "Accepted $Reason." }
    if ($Reason -eq 'incomplete staging tools' -and !($log -match 'Restore qpdf')) {
        throw 'Did not reach the payload validation step.'
    }
    if ($Reason -eq 'damaged dependency') {
        $failure = if ($IsWindows) { 'Cached asset checksum does not match: ' } else { ': FAILED' }
        $name = [IO.Path]::GetFileName($cache)
        if (!($log | Where-Object { "$_".Contains($failure) -and "$_".Contains($name) })) {
            $log | Write-Host
            throw "Did not observe checksum refusal for $name."
        }
        Write-Host "PASS checksum failure for $name"
    }
    if ((Get-FileHash -LiteralPath $binary).Hash -ne $before -or
        (Get-FileHash -LiteralPath $marker).Hash -ne $receipt) { throw "Lost working copy after $Reason." }
    if ($Reason -ne 'concurrent build') { Assert-OneOutput }
    Write-Host "PASS refused $Reason and retained the app."
}

if ($env:FROM_REVISION) {
    $profileDir = New-Item -ItemType Directory -Path "$HOME/Library/Application Support/com.karabulutumut.tabrilo.core"
    $prefs = Join-Path $profileDir 'preferences.json'
    '{"version":3,"checkUpdatesOnStartup":true,"appearance":"Dark","useTray":true,"shortcuts":{"wheel":"Primary+Shift+K"}}' |
        Set-Content -LiteralPath $prefs
    $original = (Get-FileHash $prefs).Hash
    Test-LocalBuild legacy
} else { Test-LocalBuild initial }
if ($IsMacOS) {
    $receipt = (Get-FileHash -LiteralPath $marker).Hash
    sh apps/macos/build.sh
    codesign --verify --strict --deep artifacts/development.noindex/core/Tabrilo.app
    if ((Get-FileHash -LiteralPath $marker).Hash -ne $receipt) { throw 'Developer build touched install state.' }
}
if ($env:FROM_REVISION) {
    Test-LocalBuild fast-forward
    if ((Get-FileHash $prefs).Hash -ne $original) { throw 'Installation changed the old profile.' }
}
Test-LocalBuild repeat
$before = (Get-FileHash -LiteralPath $binary).Hash
$receipt = (Get-FileHash -LiteralPath $marker).Hash
[IO.File]::Move($cache, "$cache.valid")
try {
    [IO.File]::WriteAllText($cache, 'invalid synthetic dependency')
    Assert-BuildRefused 'damaged dependency'
} finally { [IO.File]::Move("$cache.valid", $cache, $true) }
$unknown = New-Item -ItemType File -Path "$target/unknown.txt" -Value 'preserve'
Assert-BuildRefused 'unrecognized contents'
if ([IO.File]::ReadAllText($unknown.FullName) -cne 'preserve') { throw 'Unrecognized file changed.' }
[IO.File]::Delete($unknown.FullName)
if ($IsWindows) {
    $lock = [IO.FileStream]::new("$parent/.building", 'CreateNew', 'Write', 'None', 4096, [IO.FileOptions]::DeleteOnClose)
    try { Assert-BuildRefused 'concurrent build' } finally { $lock.Dispose() }
    Assert-OneOutput
    $tool = (Get-Item '.tools/qpdf-*/qpdf-*/bin/qpdf.exe').FullName
    [IO.File]::Move($tool, "$tool.valid")
    try { Assert-BuildRefused 'incomplete staging tools' } finally { [IO.File]::Move("$tool.valid", $tool) }
    $held = [IO.File]::Open($binary, 'Open', 'Read', 'Read')
    try { Assert-BuildRefused 'busy executable' } finally { $held.Dispose() }
} else {
    sh tests/macos/test-source-launch.sh
    if ($env:FROM_REVISION -and (Get-FileHash $prefs).Hash -ne $original) { throw 'Launch rewrote the old profile.' }
}
if (!$env:FROM_REVISION -and $first -ne $integration) { Test-LocalBuild fast-forward }

if ($IsWindows) {
    ./scripts/inspect-appsdk.ps1 -Payload $target -Output "$env:RUNNER_TEMP/windows-appsdk.json"
    ./scripts/inspect-office-materials.ps1 -OfficeDirectory "$target/tools/office"
    ./scripts/test-office-integrity.ps1 -Payload $target
    $env:TABRILO_TEST_OFFICE = "$target/tools/office/program/soffice.com"
    ./scripts/test.ps1 -Configuration Release
    if ($LASTEXITCODE) { throw 'Test build failed.' }
    . ./scripts/common.ps1
    Invoke-TabriloDotnet @('run','--project',$TabriloProjects.Tests,'-c','Release','--no-build','--','--source-exports')
} else {
    $env:CFFIXED_USER_HOME = (New-Item -ItemType Directory -Path "$env:RUNNER_TEMP/profile").FullName
    $env:TABRILO_MEDIA_EVIDENCE = "$env:RUNNER_TEMP/media"
    env PATH=/usr/bin:/bin $binary --self-check "$PWD/tests/fixtures/navigation.pdf"
    $inputs = @('tests/fixtures/hyperlink.docx','tests/fixtures/hyperlink.pptx')
    $hashes = (Get-FileHash $inputs).Hash
    env PATH=/usr/bin:/bin $binary --office-check "$PWD/tests/fixtures" "$env:RUNNER_TEMP/office-results"
    if (Compare-Object $hashes (Get-FileHash $inputs).Hash) { throw 'Office input hash changed.' }
}
if ((git status --porcelain)) { throw 'The local workflow left source changes.' }
