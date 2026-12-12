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
if ($env:PR_HEAD) {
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
    $parent = "$PWD/artifacts/development.noindex"
    $target = "$parent/core"
    $binary = "$target/Tabrilo.app/Contents/MacOS/Tabrilo"
    $cache = "$PWD/.tools/macos/sparkle-2.10.1.tar.xz"
    sw_vers
    uname -m
}
$PSVersionTable.PSVersion
git --version
function Measure-Tree([string] $Folder) {
    $total = 0L
    foreach ($file in (Get-ChildItem -LiteralPath $Folder -Force -Recurse -File)) {
        if (!$file.LinkType) { $total += $file.Length }
    }
    return $total
}
function Test-LocalBuild([string] $Phase) {
    if ((git status --porcelain)) { throw 'Expected a clean checkout.' }
    $revision = git rev-parse HEAD
    if ($IsWindows) {
        .\scripts\build-local.ps1
        if ($LASTEXITCODE) { throw "Windows build failed at $Phase." }
        $id = Get-Content -Raw -LiteralPath "$target/package-identity.json" | ConvertFrom-Json
        if ($id.sourceCommit -ne $revision -or $id.channel -ne 'local' -or $id.flavor -ne 'office') {
            throw 'Unexpected Windows build identity.'
        }
        $check = Start-Process $binary -ArgumentList '--self-check' -WindowStyle Hidden -Wait -PassThru
        if ($check.ExitCode) { throw 'Published self-check failed.' }
    } else {
        sh apps/macos/build.sh
        $source = plutil -extract TabriloSourceRevision raw -o - "$target/Tabrilo.app/Contents/Info.plist"
        if ($source -ne $revision) { throw 'Unexpected Mac build identity.' }
        codesign --verify --strict --deep "$target/Tabrilo.app"
    }
    if (!(Test-Path -LiteralPath $binary -PathType Leaf) -or
        @(Get-ChildItem -LiteralPath $parent -Force).Count -ne 1 -or (Test-Path artifacts/package)) {
        throw 'Missing app or retained staging/package output.'
    }
    $size = Measure-Tree $target
    $all = Measure-Tree $PWD
    Write-Host "$Phase revision=$revision outputBytes=$size checkoutBytes=$all"
    if ($Phase -eq 'initial') { $script:baseline = $all }
    if ($all -gt $script:baseline + 128MB) { throw 'Unexpected checkout growth on rebuild.' }
}
function Assert-BuildRefused([string] $Reason) {
    $PSNativeCommandUseErrorActionPreference = $false
    if ($IsWindows) { pwsh -NoProfile -File scripts/build-local.ps1 }
    else { sh apps/macos/build.sh }
    if (!$LASTEXITCODE) { throw "Accepted $Reason." }
    if ((Get-FileHash -LiteralPath $binary).Hash -ne $before -or
        (Get-FileHash -LiteralPath "$target/.tabrilo-source.sha256").Hash -ne $receipt -or
        @(Get-ChildItem -LiteralPath $parent -Force).Count -ne 1) { throw "Lost working copy after $Reason." }
    Write-Host "PASS refused $Reason and retained the app."
}

Test-LocalBuild initial
Test-LocalBuild repeat
$before = (Get-FileHash -LiteralPath $binary).Hash
$receipt = (Get-FileHash -LiteralPath "$target/.tabrilo-source.sha256").Hash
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
    $held = [IO.File]::Open($binary, 'Open', 'Read', 'Read')
    try { Assert-BuildRefused 'busy executable' } finally { $held.Dispose() }
} else {
    sh tests/macos/test-source-launch.sh
}
if ($first -ne $integration) {
    git pull --ff-only
    if ((git rev-parse HEAD) -ne $integration) { throw 'Wrong fast-forward target.' }
    Test-LocalBuild fast-forward
} else { Write-Host 'No distinct same-tree PR integration commit to fast-forward to.' }

if ($IsWindows) {
    ./scripts/test-office-integrity.ps1 -Payload $target
    ./scripts/build.ps1 -Configuration Release
    if ($LASTEXITCODE) { throw 'Test build failed.' }
    . ./scripts/common.ps1
    Invoke-TabriloDotnet @('run','--project',$TabriloProjects.Tests,'-c','Release','--no-build','--','--source-exports')
} else {
    $env:CFFIXED_USER_HOME = (New-Item -ItemType Directory -Path "$env:RUNNER_TEMP/profile").FullName
    $env:TABRILO_MEDIA_EVIDENCE = "$env:RUNNER_TEMP/media"
    env PATH=/usr/bin:/bin $binary --self-check "$PWD/tests/fixtures/navigation.pdf"
    env PATH=/usr/bin:/bin $binary --office-check "$PWD/tests/fixtures" "$env:RUNNER_TEMP/office-results"
}
if ((git status --porcelain)) { throw 'The local workflow left source changes.' }
