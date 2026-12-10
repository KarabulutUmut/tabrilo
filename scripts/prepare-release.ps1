<# Inspect one complete Windows x64 candidate for local review. #>
[CmdletBinding()]
param([Parameter(Mandatory)] [string] $Installer)
. "$PSScriptRoot/common.ps1"
$setup = Get-Item -LiteralPath $Installer
& "$PSScriptRoot/inspect-package.ps1" -Installer $setup.FullName | Out-Host
if ($LASTEXITCODE) { throw 'Windows package inspection failed.' }
$review = Get-Content (Join-Path $setup.DirectoryName 'review.json') -Raw | ConvertFrom-Json
if ($review.identity.flavor -cne 'office' -or $review.identity.channel -notin 'local','stable' -or
    $setup.Name -cne "Tabrilo-$($review.identity.version)-win-x64-Setup.exe") {
    throw 'Supply the full Windows x64 Tabrilo installer.'
}
$directory = New-Item -ItemType Directory -Force -Path "$TabriloRoot/artifacts/promotion/$($review.identity.sourceCommit)"
& "$PSScriptRoot/inspect-appsdk.ps1" -Payload (Split-Path $review.executable) -Output "$($directory.FullName)/windows-appsdk.json"
$output = Join-Path $directory.FullName 'windows-review.json'
[ordered]@{schemaVersion=2;purpose='local-review';candidates=@{'windows-x64'=$review}} |
    ConvertTo-Json -Depth 8 | Set-Content -LiteralPath $output
Write-Output "Windows promotion input: $output"
