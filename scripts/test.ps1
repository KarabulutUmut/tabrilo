<#
.SYNOPSIS
Builds and runs the Windows integration executable and documentation checks.
#>
[CmdletBinding()]
param([ValidateSet('Debug', 'Release')] [string] $Configuration = 'Release',
    [switch] $Help)
if ($Help) { Get-Help $PSCommandPath; exit 0 }
. "$PSScriptRoot/common.ps1"
try {
    & "$PSScriptRoot/check-docs.ps1" -SelfTest
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    & "$PSScriptRoot/build.ps1" -Configuration $Configuration
    if ($LASTEXITCODE -ne 0) { exit $LASTEXITCODE }
    $arguments = @('run', '--project', $TabriloProjects.Tests, '-c', $Configuration, '--no-build')
    Write-Output 'Coverage outside this suite: interactive desktop and native macOS acceptance.'
    Invoke-TabriloDotnet $arguments
    exit 0
} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
