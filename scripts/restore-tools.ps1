<#
.SYNOPSIS
Downloads checksum-pinned portable build assets into this workspace.
.PARAMETER Installer
Also downloads the portable NSIS compiler.
.PARAMETER Validation
Also downloads actionlint for repository validation.
#>
[CmdletBinding()]
param([switch] $Installer, [switch] $Validation, [switch] $Office, [switch] $Help)
if ($Help) { Get-Help $PSCommandPath; exit 0 }
. "$PSScriptRoot/common.ps1"

function Expand-VerifiedAsset([string] $Origin, [string] $Digest, [string] $Archive, [string] $Destination) {
    if (!(Test-Path -LiteralPath $Archive)) {
        $temporary = "$Archive-$([guid]::NewGuid().ToString('N')).download"
        try {
            Invoke-WebRequest $Origin -OutFile $temporary
            if ((Get-FileHash -LiteralPath $temporary -Algorithm SHA256).Hash -ne $Digest) {
                throw "Downloaded asset checksum does not match: $Origin"
            }
            [IO.File]::Move($temporary, $Archive, $false)
        } finally { [IO.File]::Delete($temporary) }
    }
    if ((Get-FileHash -LiteralPath $Archive -Algorithm SHA256).Hash -ne $Digest) {
        throw "Cached asset checksum does not match: $Archive"
    }
    if (!(Test-Path -LiteralPath $Destination)) {
        $unpacked = "$Destination-$([guid]::NewGuid().ToString('N'))"
        [IO.Compression.ZipFile]::ExtractToDirectory($Archive, $unpacked)
        [IO.Directory]::Move($unpacked, $Destination)
    }
    Write-Output "Verified $Archive ($Digest)"
}

try {
    $tools = Join-Path $TabriloRoot '.tools'
    $null = New-Item -ItemType Directory -Path $tools -Force
    $pins = (Get-Content (Join-Path $TabriloRoot 'shared/dependencies.json') -Raw | ConvertFrom-Json).assets
    Expand-VerifiedAsset $pins.qpdf.url $pins.qpdf.sha256 (Join-Path $tools "qpdf-$($pins.qpdf.version).zip") (Join-Path $tools "qpdf-$($pins.qpdf.version)")
    if ($Validation) {
        Expand-VerifiedAsset $pins.actionlint.url $pins.actionlint.sha256 (Join-Path $tools 'actionlint.zip') (Join-Path $tools 'actionlint')
    }
    if ($Office) {
        $msi = Join-Path $tools "LibreOffice_$($pins.office.version).msi"
        if (!(Test-Path -LiteralPath $msi)) {
            $partial = "$msi-$([guid]::NewGuid().ToString('N')).download"
            try {
                Invoke-WebRequest $pins.office.url -OutFile $partial
                if ((Get-FileHash $partial).Hash -ne $pins.office.sha256) { throw 'Office MSI digest mismatch.' }
                [IO.File]::Move($partial, $msi, $false)
            } finally { [IO.File]::Delete($partial) }
        }
        if ((Get-FileHash $msi).Hash -ne $pins.office.sha256) { throw 'Cached Office MSI digest mismatch.' }
    }
    if ($Installer) {
        $nsisZip = Join-Path $tools 'nsis-3.13.zip'
        $origin = $pins.nsis.url
        if (!(Test-Path -LiteralPath $nsisZip)) {
            $landing = (Invoke-WebRequest $origin).Content
            $download = [regex]::Match($landing, 'https://downloads\.sourceforge\.net/project/nsis/NSIS%203/3\.13/nsis-3\.13\.zip\?[^"''<> ]+')
            if (!$download.Success) { throw 'The upstream NSIS download link is unavailable.' }
            $origin = [Net.WebUtility]::HtmlDecode($download.Value)
        }
        Expand-VerifiedAsset $origin $pins.nsis.sha256 $nsisZip (Join-Path $tools 'nsis-unpacked')
    }
    exit 0
} catch { [Console]::Error.WriteLine($_.Exception.Message); exit 1 }
