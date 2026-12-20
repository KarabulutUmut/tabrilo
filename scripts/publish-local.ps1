# Internal publisher for the empty, locked stage created by build-local.ps1.
[CmdletBinding()]
param([Parameter(Mandatory)] [ValidatePattern('^[0-9a-f]{32}$')] [string] $LocalStage)
. "$PSScriptRoot/common.ps1"
try {
    $Version = ([xml](Get-Content -Raw (Join-Path $TabriloRoot 'Directory.Build.props'))).Project.PropertyGroup.Version
    if (@($Version.Split('.') | Where-Object { [int]$_ -gt 65535 }).Count) { throw 'Version parts must be at most 65535.' }
    $qpdf = Join-Path $TabriloRoot '.tools/qpdf-12.4.3/qpdf-12.4.3-msvc64/bin/qpdf.exe'
    if (!(Test-Path -LiteralPath $qpdf)) { throw 'Restore qpdf with scripts/restore-tools.ps1.' }
    $commit = git -C $TabriloRoot rev-parse HEAD
    if ($LASTEXITCODE -or $commit -cnotmatch '^[0-9a-f]{40}$') { throw 'A source commit is required.' }
    $run = [DateTimeOffset]::UtcNow.ToString('yyyyMMdd-HHmmss') + '-' + [guid]::NewGuid().ToString('N').Substring(0, 8)
    $output = Join-Path $TabriloRoot "artifacts/local/.build-$LocalStage"
    $stage = Get-Item -LiteralPath $output -Force
    if (!$stage.PSIsContainer -or $stage.LinkType -or (Get-ChildItem -LiteralPath $output -Force)) {
        throw 'Expected a fresh local build directory.'
    }
    $payload = Join-Path $output 'payload'
    Invoke-TabriloDotnet @('restore', $TabriloProjects.Solution, '--locked-mode')
    Invoke-TabriloDotnet @('publish', $TabriloProjects.App, '-c', 'Release', '-r', 'win-x64',
        '--self-contained', 'true', '-p:PublishTrimmed=false', '--no-restore', "-p:Version=$Version",
        '-p:TabriloFlavor=office', '-p:TabriloChannel=local', "-p:SourceRevisionId=$commit", '-o', $payload)

    $msi = Join-Path $TabriloRoot '.tools/LibreOffice_26.8.3.msi'
    $pin = (Get-Content -Raw (Join-Path $TabriloRoot 'shared/dependencies.json') | ConvertFrom-Json).assets.office
    if (!(Test-Path -LiteralPath $msi) -or (Get-FileHash -LiteralPath $msi).Hash -ne $pin.sha256) {
        throw "Place the verified LibreOffice MSI from $($pin.url) at $msi before packaging."
    }
    $office = Join-Path $payload 'tools/office'
    $arguments = @('/a', ('"' + $msi + '"'), '/qn', ('TARGETDIR="' + $office + '"'))
    $extract = Start-Process msiexec.exe -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden
    if ($extract.ExitCode -ne 0 -or !(Test-Path -LiteralPath (Join-Path $office 'program/soffice.com'))) {
        throw "Local Office extraction failed ($($extract.ExitCode))."
    }

    $licenses = Join-Path $payload 'licenses'
    [ordered]@{ schemaVersion = 1; os = 'windows'; architecture = 'x64'; minimumBuild = 19041
        channel = 'local'; version = $Version; flavor = 'office'; sourceCommit = $commit
        build = $run } | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $payload 'package-identity.json')
    $null = New-Item -ItemType Directory -Path $licenses
    Copy-Item -LiteralPath (Join-Path $TabriloRoot 'LICENSE'),(Join-Path $TabriloRoot 'THIRD_PARTY_NOTICES.txt') -Destination $licenses
    Copy-Item -LiteralPath (Join-Path $TabriloRoot 'packaging/licenses') -Destination (Join-Path $licenses 'Upstream') -Recurse
    $packages = Join-Path $TabriloRoot '.nuget/packages'
    $lock = Get-Content (Join-Path $TabriloRoot 'apps/windows/Tabrilo.Windows/packages.lock.json') -Raw | ConvertFrom-Json -AsHashtable
    foreach ($framework in $lock.dependencies.Values) {
        foreach ($dependency in $framework.GetEnumerator()) {
            if (!$dependency.Value.resolved) { continue }
            $id = $dependency.Key.ToLowerInvariant()
            $versionRoot = Join-Path $packages "$id/$($dependency.Value.resolved)"
            Get-ChildItem -LiteralPath $versionRoot -File | Where-Object Name -Match '^(license|copyright|notice|third-party-notices)(\.|$)' |
                ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $licenses "$id-$($_.Name)") }
        }
    }
    foreach ($runtime in 'microsoft.netcore.app.runtime.win-x64','microsoft.windowsdesktop.app.runtime.win-x64') {
        $runtimeRoot = Join-Path $packages "$runtime/10.0.16"
        Get-ChildItem -LiteralPath $runtimeRoot -File | Where-Object Name -Match '^(license|third-party-notices)(\.|$)' |
            ForEach-Object { Copy-Item -LiteralPath $_.FullName -Destination (Join-Path $licenses "$runtime-$($_.Name)") }
    }
    . "$PSScriptRoot/package-materials.ps1"
    Write-TabriloMaterials $payload $packages $lock
    if (!(Test-Path -LiteralPath (Join-Path $payload 'Tabrilo.exe')) -or
        !(Test-Path -LiteralPath (Join-Path $payload 'tools/qpdf/qpdf.exe'))) {
        throw 'The payload is incomplete.'
    }
    $check = Start-Process (Join-Path $payload 'Tabrilo.exe') -ArgumentList '--self-check' -Wait -PassThru -WindowStyle Hidden
    if ($check.ExitCode) { throw "Packaged application self-check failed ($($check.ExitCode))." }
    exit 0
} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
