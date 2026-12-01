<# Migrate an actual retained 0.2.0 isolated installation using a newer full Setup. #>
[CmdletBinding()]
param([Parameter(Mandatory)] [string] $LegacyInstaller)
. "$PSScriptRoot/common.ps1"
$legacy = Get-Item -LiteralPath $LegacyInstaller
$id = Get-Content -Raw (Join-Path $legacy.DirectoryName 'payload/package-identity.json') | ConvertFrom-Json
if ($id.sourceCommit -cne 'ff2c490391384158a15bdd1a9694541c8728a1bb' -or
    $id.channel -cne 'isolated-test' -or $id.version -ne '0.2.0' -or
    $legacy.Name -cnotmatch '^((?:Tabrilo-Isolated)-[0-9a-f]{12})-0\.2\.0-win-x64-(core|office)-Setup\.exe$') {
    throw 'Supply a retained isolated Windows acceptance installer from the 0.2.0 baseline.'
}
$identity = $Matches[1]
if ($Matches[2] -ne $id.flavor -or (Get-Content -Raw "$($legacy.FullName).sha256").Trim() -ne
    "$((Get-FileHash $legacy.FullName).Hash)  $($legacy.Name)") { throw 'Legacy installer checksum or identity differs.' }
if (Test-Path "HKCU:/Software/$identity") { throw 'This isolated identity is already installed.' }
& "$PSScriptRoot/package.ps1" -IsolatedTest -IsolatedId $identity | Tee-Object -Variable package | Out-Host
if ($LASTEXITCODE) { exit $LASTEXITCODE }
$newSetup = @($package | Where-Object { $_ -is [string] -and $_.StartsWith('Installer: ') })
if ($newSetup.Count -ne 1) { throw 'Expected one new isolated full installer.' }
Invoke-TabriloDotnet @('run','--project',$TabriloProjects.Tests,'-c','Release','--',
    '--manual-migration',$legacy.FullName,$newSetup[0].Substring(11))
