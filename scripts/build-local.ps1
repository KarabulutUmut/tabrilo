#requires -Version 7.0
<# Build the full app in this checkout only. Never start an interactive session. #>
[CmdletBinding()]
param()
. "$PSScriptRoot/common.ps1"

function Assert-PlainDirectory([string] $Path) {
    $dir = [IO.DirectoryInfo]::new($Path)
    if (!$dir.Exists -or ($dir.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
        throw "Expected a physical directory: $Path"
    }
}

# Include hidden entries and empty directories. Never descend through a junction.
function Get-SourceDigest([string] $Root) {
    Assert-PlainDirectory $Root
    $pending = [Collections.Generic.Stack[string]]::new()
    $pending.Push($Root)
    $lines = [Collections.Generic.List[string]]::new()
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        while ($pending.Count) {
            foreach ($entry in [IO.DirectoryInfo]::new($pending.Pop()).EnumerateFileSystemInfos()) {
                if ($entry.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw "Linked entry: $entry" }
                $name = [IO.Path]::GetRelativePath($Root, $entry.FullName)
                if ($entry -is [IO.DirectoryInfo]) {
                    $pending.Push($entry.FullName)
                    $lines.Add("dir $name")
                } elseif ($name -cne '.tabrilo-source.sha256') {
                    $file = $entry.OpenRead()
                    try { $lines.Add([BitConverter]::ToString($sha.ComputeHash($file)) + " $name") }
                    finally { $file.Dispose() }
                }
            }
        }
        $lines.Sort([StringComparer]::Ordinal)
        $bytes = [Text.Encoding]::UTF8.GetBytes([string]::Join([char]10, $lines))
        return [BitConverter]::ToString($sha.ComputeHash($bytes)).Replace('-', '')
    } finally { $sha.Dispose() }
}

function Assert-Idle([string] $Path) {
    if (Get-Process -Name Tabrilo -ErrorAction SilentlyContinue) {
        throw 'Quit Tabrilo from the notification area before building.'
    }
    if ([IO.Directory]::Exists($Path)) {
        Assert-PlainDirectory $Path
        $exe = Join-Path $Path 'Tabrilo.exe'
        if ([IO.FileInfo]::new($exe).Attributes -band [IO.FileAttributes]::ReparsePoint) {
            throw "Expected a regular executable at $exe."
        }
        try { [IO.File]::Open($exe, 'Open', 'ReadWrite', 'None').Dispose() }
        catch { throw "Missing or busy app at $exe. Quit Tabrilo and close files in the build folder." }
    }
}

function Assert-LocalPayload([string] $Path, [string] $Revision) {
    Assert-PlainDirectory $Path
    if (!(Test-Json -LiteralPath "$Path/package-identity.json" -SchemaFile "$TabriloRoot/shared/contracts/windows-package.schema.json")) {
        throw "Invalid source identity at $Path."
    }
    $identity = Get-Content -Raw -LiteralPath "$Path/package-identity.json" | ConvertFrom-Json
    if ($identity.channel -cne 'local' -or $identity.architecture -cne 'x64' -or $identity.flavor -cne 'office' -or
        ($Revision -and $identity.sourceCommit -cne $Revision) -or
        !(Test-Path -LiteralPath "$Path/tools/office/program/soffice.com" -PathType Leaf) -or
        !(Test-Path -LiteralPath "$Path/tools/qpdf/qpdf.exe" -PathType Leaf)) {
        throw "Expected a complete local Windows x64 build at $Path."
    }
}

function Remove-BuildStage([string] $Path) {
    if ([IO.Path]::GetDirectoryName($Path) -cne $parent -or [IO.Path]::GetFileName($Path) -cne ".build-$token") {
        throw 'Unexpected build cleanup path.'
    }
    Assert-PlainDirectory $parent
    Assert-PlainDirectory $Path
    Remove-Item -LiteralPath $Path -Recurse -Force
}

$parent = [IO.Path]::GetFullPath("$TabriloRoot/artifacts/local")
$target = Join-Path $parent 'windows-x64'
$token = [guid]::NewGuid().ToString('N')
$stage = Join-Path $parent ".build-$token"
$created = $false
$published = $false
$lock = $null
try {
    if (!$IsWindows -or [Environment]::OSVersion.Version.Build -lt 19041 -or
        [Runtime.InteropServices.RuntimeInformation]::OSArchitecture -ne 'X64' -or
        [Runtime.InteropServices.RuntimeInformation]::ProcessArchitecture -ne 'X64') {
        throw 'Use x64 PowerShell 7 on Windows 10 build 19041 or newer.'
    }
    $revision = git -C $TabriloRoot rev-parse HEAD
    if ($LASTEXITCODE -or $revision -cnotmatch '^[a-f0-9]{40}$') { throw 'Build from a Git clone.' }
    foreach ($path in "$TabriloRoot/artifacts", $parent) {
        $null = [IO.Directory]::CreateDirectory($path)
        Assert-PlainDirectory $path
    }
    $lock = [IO.FileStream]::new("$parent/.building", 'CreateNew', 'Write', 'None', 4096, [IO.FileOptions]::DeleteOnClose)
    Assert-Idle $target
    $prior = [IO.Directory]::Exists($target)
    if ($prior) {
        $receipt = "$target/.tabrilo-source.sha256"
        $marker = [IO.FileInfo]::new($receipt)
        if (!$marker.Exists -or $marker.Length -ne 64 -or ($marker.Attributes -band [IO.FileAttributes]::ReparsePoint)) {
            throw "Unrecognized output: $target"
        }
        $expected = [IO.File]::ReadAllText($receipt)
        Assert-LocalPayload $target
    } elseif (Test-Path -LiteralPath $target) { throw "Unrecognized output: $target" }

    $null = New-Item -ItemType Directory -Path $stage
    $created = $true
    & "$PSHOME/pwsh.exe" -NoProfile -File "$PSScriptRoot/restore-tools.ps1" -Office
    if ($LASTEXITCODE) { throw "Tool restore failed ($LASTEXITCODE)." }
    & "$PSHOME/pwsh.exe" -NoProfile -File "$PSScriptRoot/publish-local.ps1" -LocalStage $token
    if ($LASTEXITCODE) { throw "Payload build failed ($LASTEXITCODE)." }

    $next = Join-Path $stage 'payload'
    Assert-LocalPayload $next $revision
    $digest = Get-SourceDigest $next
    [IO.File]::WriteAllText("$next/.tabrilo-source.sha256", $digest)
    $previous = Join-Path $stage 'previous'
    if ($prior -and ((Get-SourceDigest $target) -cne $expected -or [IO.File]::ReadAllText($receipt) -cne $expected)) {
        throw "The previous build has changed: $target"
    }
    Assert-Idle $target
    if ($prior) { [IO.Directory]::Move($target, $previous) }
    try { [IO.Directory]::Move($next, $target) }
    catch {
        if ($prior) { [IO.Directory]::Move($previous, $target) }
        throw
    }
    $published = $true
} catch {
    [Console]::Error.WriteLine($_.Exception.Message)
    if ($created -and [IO.Directory]::Exists("$stage/previous")) {
        [Console]::Error.WriteLine("Rollback failed. Preserve $stage/previous and restore it to $target once that path is clear.")
    }
    [Console]::Error.WriteLine("Quit Tabrilo, inspect $parent and move any unfamiliar output aside before retrying.")
    exit 1
} finally {
    try {
        if ($created -and ($published -or ![IO.Directory]::Exists("$stage/previous"))) { Remove-BuildStage $stage }
    } finally { if ($lock) { $lock.Dispose() } }
}
Write-Output "Application: $(Join-Path $target 'Tabrilo.exe')"
exit 0
