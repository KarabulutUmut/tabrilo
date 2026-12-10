[CmdletBinding()]
param()
. "$PSScriptRoot/common.ps1"
# Every invocation owns a fresh installation. Retain the installers until the runner is discarded.
$kind='Tabrilo-Isolated-'+[guid]::NewGuid().ToString('N').Substring(0,12)
$root=Join-Path $env:LOCALAPPDATA "Programs/$kind"
if ((Test-Path -LiteralPath $root) -or (Test-Path "HKCU:/Software/$kind")) { throw 'Expected a fresh isolated identity.' }
$evidence=(New-Item -ItemType Directory -Path "$TabriloRoot/artifacts/tests/retention-$kind").FullName
$rows=@()
function Run($file,$arguments) {
    $p=Start-Process -FilePath $file -ArgumentList $arguments -WindowStyle Hidden -PassThru -Wait
    if ($p.ExitCode) { throw "Failed $([IO.Path]::GetFileName($file)): $($p.ExitCode)" }
}
foreach($i in 0..3) {
    $v="0.3.$i"
    & "$PSScriptRoot/package.ps1" -Version $v -IsolatedTest -IsolatedId $kind | Tee-Object -Variable build | Out-Host
    if ($LASTEXITCODE) { throw 'Isolated build failed.' }
    $setup=@($build|Where-Object { $_ -is [string] -and $_.StartsWith('Installer: ') })
    if ($setup.Count -ne 1) {throw 'Expected one installer.'}
    $exe=$setup[0].Substring(11)
    $payload=Join-Path (Split-Path $exe) payload
    $stageBytes=(Get-ChildItem -LiteralPath $payload -Recurse -File -Force|Measure-Object Length -Sum).Sum
    Run $exe '/S'
    $active=Get-ItemPropertyValue "HKCU:/Software/$kind" Version
    $versions=@(Get-ChildItem -LiteralPath "$root/versions" -Directory)
    if ($active -ne $v -or $versions.Count -ne [Math]::Min(2,$i+1)) {throw 'Unexpected active version or retention count.'}
    Run "$root/versions/$v/Tabrilo.exe" '--self-check'
    $previous=$null
    if ($i -gt 0) {
        $previous=Get-ItemPropertyValue "HKCU:/Software/$kind" Recovery
        if ($previous -ne "0.3.$($i-1)") {throw 'Wrong recovery version.'}
        Run "$root/versions/$previous/Tabrilo.exe" '--self-check'
    }
    $rows+=@{version=$v;recovery=$previous;folders=$versions.Name;stagedPayloadBytes=$stageBytes;
        setupBytes=(Get-Item -LiteralPath $exe).Length;rootBytes=(Get-ChildItem -LiteralPath $root -Recurse -File -Force|Measure-Object Length -Sum).Sum}
    $rows|ConvertTo-Json -Depth 4|Set-Content "$evidence/measurements.json"
    # Only discard expanded build intermediates created by this invocation on an ephemeral runner.
    if($env:RUNNER_ENVIRONMENT -eq 'github-hosted' -and $env:GITHUB_ACTIONS -eq 'true') {
        $resolved=(Resolve-Path -LiteralPath $payload).Path
        $expected=[IO.Path]::GetFullPath("$TabriloRoot/artifacts/package/isolated-test/$v")
        if(!$resolved.StartsWith($expected+[IO.Path]::DirectorySeparatorChar,[StringComparison]::OrdinalIgnoreCase) -or
           [IO.Path]::GetFileName($resolved) -cne 'payload' -or
           (Get-Content -Raw "$resolved/package-identity.json"|ConvertFrom-Json).version -ne $v){throw 'Unexpected build output.'}
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
$uninstall="$root/versions/$v/Uninstall.exe"
$copy=Join-Path $evidence uninstall.exe
Copy-Item -LiteralPath $uninstall -Destination $copy
Run $copy ('/S _?='+(Split-Path $uninstall))
if ((Test-Path -LiteralPath $root) -or (Test-Path "HKCU:/Software/$kind")) {throw 'Isolated installation was not fully removed.'}
Write-Output "Four installed full versions, health checks, bounded retention and uninstall verified: $evidence"
