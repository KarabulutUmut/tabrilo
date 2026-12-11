<# Runs the NSIS installer against small synthetic core and Office payloads under a fresh per-user identity. #>
. "$PSScriptRoot/common.ps1"
. "$PSScriptRoot/compile-installer.ps1"
$kind = 'Tabrilo-Receipt-Test-' + [guid]::NewGuid().ToString('N')
$work = Join-Path $TabriloRoot "artifacts/tests/$kind"
$install = Join-Path $env:LOCALAPPDATA "Programs/$kind"
function BuildFixture($label, $version, [bool] $office) {
    $output = Join-Path $work $label
    $payload = Join-Path $output 'payload'
    $null = New-Item -ItemType Directory -Path "$payload/licenses"
    $compiler = "$env:WINDIR/Microsoft.NET/Framework64/v4.0.30319/csc.exe"
    "internal class Health { static int Main(string[] args) { return args.Length == 1 && args[0] == `"--self-check`" ? 0 : 1; } }" | Set-Content "$output/health.cs"
    & $compiler /nologo "/out:$payload\Tabrilo.exe" "$output\health.cs" | Out-Host
    if ($LASTEXITCODE) { throw 'Fixture compile failed' }
    [IO.File]::WriteAllText("$payload/label.txt", $label)
    if ($office) {
        $null = New-Item -ItemType Directory -Path "$payload/tools/office"
        [IO.File]::WriteAllText("$payload/tools/office/sample", 'optional')
    }
    New-TabriloInstaller $payload $output $version $kind $office | Out-Host
    return (Get-ChildItem -LiteralPath $output -Filter '*Setup.exe').FullName
}
function RunSetup($exe, $expected = 0) {
    $arguments = '/S'
    if ([IO.Path]::GetFileName($exe) -eq 'Uninstall.exe') {
        $arguments += ' _?=' + (Split-Path $exe)
        $copy = Join-Path $work 'remove.exe'
        Copy-Item -LiteralPath $exe -Destination $copy -Force
        $exe = $copy
    }
    $process = Start-Process -FilePath $exe -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden
    if ($expected -ne $process.ExitCode) { throw "Expected $expected from $exe, got $($process.ExitCode)." }
}
function Require($value, $message) { if (!$value) { throw $message } }

$core = BuildFixture 'core' '1.0.0' $false
$changed = BuildFixture 'changed' '1.0.0' $false
$office = BuildFixture 'office' '1.0.0' $true
$upgrade = BuildFixture 'next' '1.0.1' $false
$v1 = Join-Path $install 'versions/1.0.0'
$v2 = Join-Path $install 'versions/1.0.1'
# Recreate the durable state at the publication/registration boundary. An incomplete
# tree must be refused. A complete, matching tree can finish registration on retry.
$null = New-Item -ItemType Directory -Path (Split-Path $v1)
Copy-Item -LiteralPath "$work/core/payload" -Destination $v1 -Recurse
Remove-Item -LiteralPath "$v1/licenses/NSIS-COPYING.txt"
RunSetup $core 2
Require (!(Test-Path "HKCU:/Software/$kind/Versions")) 'Incomplete installation was registered.'
Copy-Item -LiteralPath "$work/core/payload/licenses/NSIS-COPYING.txt" -Destination "$v1/licenses"
RunSetup $core
Require (Test-Path "$v1/Uninstall.exe") 'Retry failed to complete interrupted registration.'
RunSetup $office 2
RunSetup $changed 2
Require ((Get-Content "$v1/label.txt") -eq 'core' -and !(Test-Path "$v1/tools/office")) 'Unexpected core component change.'
RunSetup $core
Remove-Item -LiteralPath "$v1/licenses/NSIS-COPYING.txt"
$lock = [IO.File]::Open("$v1/Tabrilo.exe", 'Open', 'Read', 'None')
try { RunSetup $core 1 } finally { $lock.Dispose() }
Require (!(Test-Path "$v1/licenses/NSIS-COPYING.txt")) 'Failed repair altered installed entries.'
RunSetup $core
Require (Test-Path "$v1/licenses/NSIS-COPYING.txt") 'Missing file was not repaired.'
RunSetup "$v1/Uninstall.exe"
RunSetup $office
RunSetup $core 2
Require ((Get-Content "$v1/tools/office/sample") -eq 'optional') 'Office was lost on same-version rejection.'
[IO.File]::WriteAllText("$v1/keep.txt", 'unrelated')
RunSetup $upgrade
Require ((Get-Content "$v2/label.txt") -eq 'next' -and !(Test-Path "$v2/tools/office")) 'New core version is incomplete.'
$rows = @()
foreach ($v in '1.0.2','1.0.3','1.0.4') {
    $fixture = BuildFixture "version-$v" $v $false
    RunSetup $fixture
    $active = Get-ItemPropertyValue "HKCU:/Software/$kind" Version
    $keep = Get-ItemPropertyValue "HKCU:/Software/$kind" Recovery
    Require ($active -eq $v -and $keep -eq ('1.0.' + ([int]$v.Split('.')[2] - 1))) 'Incorrect recovery version.'
    $prior = Join-Path "$install/versions" $keep
    $health = Start-Process "$prior/Tabrilo.exe" -ArgumentList '--self-check' -WindowStyle Hidden -Wait -PassThru
    Require ($health.ExitCode -eq 0) 'Recovery executable failed.'
    $names = @(Get-ChildItem "$install/versions" -Directory | Select-Object -ExpandProperty Name)
    Require ($names.Count -eq 3 -and $names -contains '1.0.0' -and $names -contains $v -and $names -contains $keep) 'Unexpected retention.'
    Require ((Get-Content "$v1/keep.txt") -eq 'unrelated') 'Unknown file was altered.'
    $rows += @{version=$v;recovery=$keep;held='1.0.0';bytes=(Get-ChildItem $install -Recurse -File | Measure-Object Length -Sum).Sum}
}
$rows | ConvertTo-Json | Set-Content "$work/retention.json"
# Re-run the same registered pruning decision on one synthetic surplus tree, changing
# only the reason it is ineligible. A held file must never partially retire the tree.
$helper="$work/version-1.0.4/PayloadReceipt.exe"
Remove-Item -LiteralPath "$v1/keep.txt"
$target="$v1/label.txt"
$original=[IO.File]::ReadAllBytes($target)
$sentinel=(New-Item -ItemType Directory "$work/outside").FullName
[IO.File]::WriteAllText("$sentinel/sentinel","external")
foreach($reason in 'altered','incomplete','linked','locked') {
    $lock=$null
    try {
        switch($reason){
            altered {[IO.File]::WriteAllText($target,'altered')}
            incomplete {Remove-Item -LiteralPath $target}
            linked {$null=New-Item -ItemType Junction -Path "$v1/foreign" -Target $sentinel}
            locked {$lock=[IO.File]::Open($target,'Open','Read','None')}
        }
        & $helper retain $kind '1.0.4' '1.0.3'
        Require ($LASTEXITCODE -eq 0 -and (Test-Path "$v1/Tabrilo.exe") -and
            (Get-ItemPropertyValue "HKCU:/Software/$kind" RetentionReport) -like '*inspection 1') "Lost $reason surplus."
        Require ((Get-Content "$sentinel/sentinel") -eq 'external') 'Linked target was changed.'
        if($reason -eq 'altered'){Require ((Get-Content $target) -ceq 'altered') 'Changed file was overwritten.'}
        if($reason -eq 'incomplete'){Require (!(Test-Path $target)) 'Missing file was silently restored.'}
    } finally {
        if($lock){$lock.Dispose()}
        if($reason -eq 'linked'){[IO.Directory]::Delete("$v1/foreign")}
        if($reason -in 'altered','incomplete'){[IO.File]::WriteAllBytes($target,$original)}
    }
}
[IO.File]::WriteAllText("$v1/keep.txt", 'unrelated')
RunSetup "$install/versions/1.0.4/Uninstall.exe"
Require (!(Test-Path "$v1/tools/office/sample") -and !(Test-Path "$v1/Tabrilo.exe") -and !(Test-Path $v2) -and
    (Get-Content "$v1/keep.txt") -eq 'unrelated') 'Uninstall did not respect version ownership.'
# Remove just our synthetic marker and its now-empty parents.
Remove-Item -LiteralPath "$v1/keep.txt"
foreach ($dir in $v1, (Split-Path $v1), $install) { [IO.Directory]::Delete($dir) }
Write-Output "PASS interrupted registration recovery, component transitions, changed bits, identical reinstall, blocked and successful repair, upgrade and uninstall. $work"
