[CmdletBinding()]
param()
. "$PSScriptRoot/common.ps1"
# Every invocation owns a fresh installation. Retain the installers until the runner is discarded.
$kind='Tabrilo-Isolated-'+[guid]::NewGuid().ToString('N').Substring(0,12)
$root=Join-Path $env:LOCALAPPDATA "Programs/$kind"
if ((Test-Path -LiteralPath $root) -or (Test-Path "HKCU:/Software/$kind")) { throw 'Expected a fresh isolated identity.' }
$evidence=(New-Item -ItemType Directory -Path "$TabriloRoot/artifacts/tests/retention-$kind").FullName
$rows=@()
& "$PSScriptRoot/build.ps1" -Configuration Release
if ($LASTEXITCODE) {throw 'Could not build the installed renderer checks.'}
function Check-Renderer($version) {
    $dir=Join-Path $root "versions/$version"
    Invoke-TabriloDotnet @('run','--project',$TabriloProjects.Tests,'-c','Release','--no-build','--','--installed-layout',
        (Join-Path $dir 'tools/office/program/soffice.com'))
    $known=[Collections.Generic.HashSet[string]]::new([StringComparer]::OrdinalIgnoreCase)
    foreach($line in [IO.File]::ReadLines("$dir/payload.receipt") | Select-Object -Skip 1) {
        $null=$known.Add($line.Split([char]9)[1])
    }
    $unlisted=@(Get-ChildItem -LiteralPath $dir -File -Force -Recurse | ForEach-Object {
        $relative=[IO.Path]::GetRelativePath($dir,$_.FullName)
        if(!$known.Contains($relative)){$relative}
    })
    $workers=@(Get-Process soffice,soffice.bin -ErrorAction SilentlyContinue | Where-Object { $_.Path -and $_.Path.StartsWith($dir+'\',[StringComparison]::OrdinalIgnoreCase) })
    $report=@{version=$version;unlisted=$unlisted;pythonCaches=@($unlisted -like '*.pyc');workers=$workers.Count}
    $report | ConvertTo-Json -Depth 3 | Set-Content "$evidence/render-$v-$version.json"
    if(@($unlisted | Where-Object {$_ -notin 'payload.receipt','Uninstall.exe'}).Count -or $workers.Count){throw 'Unexpected installed renderer files or surviving workers.'}
}
function Run($file,$arguments) {
    $p=Start-Process -FilePath $file -ArgumentList $arguments -WindowStyle Hidden -PassThru -Wait
    if ($p.ExitCode) { throw "Failed $([IO.Path]::GetFileName($file)): $($p.ExitCode)" }
}
function FileBytes($dir) {
    if (![IO.Directory]::Exists($dir)) {return [long]0}
    [long]$bytes=0
    foreach($file in [IO.DirectoryInfo]::new($dir).EnumerateFiles('*',[IO.SearchOption]::AllDirectories)) { $bytes+=$file.Length }
    return $bytes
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
    $freeBefore=(Get-PSDrive -Name ([IO.Path]::GetPathRoot($root).Substring(0,1))).Free
    $p=Start-Process -FilePath $exe -ArgumentList '/S' -WindowStyle Hidden -PassThru
    [long]$peakStage=0
    $vanishedSamples=0
    do {
        # Never traverse the active or retiring trees while Setup validates or moves them.
        # Only the temporary staging sample may disappear. Quiescent root measurements stay strict.
        foreach($stage in Get-ChildItem -LiteralPath "$root/versions" -Directory -ErrorAction SilentlyContinue |
                Where-Object {$_.Name -notmatch '^\d+\.\d+\.\d+$' -and !$_.Name.StartsWith('.retiring-')}) {
            try { $peakStage=[Math]::Max($peakStage,(FileBytes $stage.FullName)) }
            catch {
                if(($_.Exception.GetBaseException().HResult -band 0xffff) -notin 2,3){throw}
                $vanishedSamples++
            }
        }
    } while (!$p.WaitForExit(2000))
    if($p.ExitCode){throw "Isolated Setup exited $($p.ExitCode)"}
    $active=Get-ItemPropertyValue "HKCU:/Software/$kind" Version
    $versions=@(Get-ChildItem -LiteralPath "$root/versions" -Directory)
    if ($active -ne $v -or $versions.Count -ne [Math]::Min(2,$i+1)) {throw 'Unexpected active version or retention count.'}
    Run "$root/versions/$v/Tabrilo.exe" '--self-check'
    Check-Renderer $v
    $previous=$null
    if ($i -gt 0) {
        $previous=Get-ItemPropertyValue "HKCU:/Software/$kind" Recovery
        if ($previous -ne "0.3.$($i-1)") {throw 'Wrong recovery version.'}
        Run "$root/versions/$previous/Tabrilo.exe" '--self-check'
        Check-Renderer $previous
    }
    $rows+=@{version=$v;recovery=$previous;folders=$versions.Name;stagedPayloadBytes=$stageBytes;
        observedPeakInstallerStageBytes=$peakStage;vanishedStageSamples=$vanishedSamples;
        updateCacheBytes=(FileBytes "$env:LOCALAPPDATA/$kind/Updates");freeBeforeSetup=$freeBefore;
        freeAfterChecks=(Get-PSDrive -Name ([IO.Path]::GetPathRoot($root).Substring(0,1))).Free;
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
