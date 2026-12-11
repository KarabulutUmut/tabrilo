[CmdletBinding()]
param()
. "$PSScriptRoot/common.ps1"
$assets=(Get-Content -Raw "$TabriloRoot/shared/macos-dependencies.json"|ConvertFrom-Json).assets
$webp=@((Get-Content -Raw "$TabriloRoot/packaging/licenses/LibreOffice-external.json"|ConvertFrom-Json).archives|Where-Object name -ceq 'LIBWEBP')
if ($webp.Count -ne 1 -or $webp[0].url -cnotlike "*/libwebp-$($assets.webp.version).tar.gz" -or $assets.qpdf.version -cne '12.4.3') {throw 'Review corresponding source pins before fetching.'}
$dest=(New-Item -ItemType Directory -Force -Path "$TabriloRoot/artifacts/materials/macos-native-$($assets.qpdf.version)-$($assets.sparkle.version)").FullName
$items=@(
    @{name='Sparkle-source.tar.gz';url=$assets.sparkle.sourceURL;sha=$assets.sparkle.sourceSHA256},
    @{name='libarchive-source.tar.xz';url=$assets.archive.url;sha=$assets.archive.sha256},
    @{name='webp-source.tar.gz';url=$webp[0].url;sha=$webp[0].sha256},
    @{name='qpdf-source.tar.gz';url='https://github.com/qpdf/qpdf/releases/download/v12.4.3/qpdf-12.4.3.tar.gz';sha='c65364f01a47bdbbe3347288fcb47974138192b780827ef815fc677429733563'})
$records=@(foreach($a in $items){
    $path=Join-Path $dest $a.name
    if(!(Test-Path -LiteralPath $path)){
        $part="$path.$([guid]::NewGuid().ToString('N')).partial"
        curl.exe --fail --silent --show-error --location --retry 2 --proto '=https' --proto-redir '=https' --output $part $a.url
        if($LASTEXITCODE -or (Get-FileHash -LiteralPath $part).Hash -ne $a.sha){throw "Invalid $($a.name) archive."}
        [IO.File]::Move($part,$path,$false)
    }
    if ((Get-FileHash -LiteralPath $path).Hash -ne $a.sha){throw 'Changed source archive.'}
    [ordered]@{file=$a.name;source=$a.url;sha256=$a.sha;bytes=(Get-Item -LiteralPath $path).Length}
})
$local=@($assets.archive.localPatch,'apps/macos/sparkle-download-redirect.patch','apps/macos/build-downloader.sh','apps/macos/TabriloReleaseRedirect.h','apps/macos/build.sh','apps/macos/restore-runtime.sh','apps/macos/restore-archive.sh','apps/macos/fetch-dependency.sh','shared/macos-dependencies.json')
foreach($f in $local){
    $p=Join-Path $TabriloRoot $f
    if(!(Test-Path -LiteralPath $p)){throw "Missing material $f"}
    $rel=Join-Path $dest $f
    [void](New-Item -ItemType Directory -Force -Path (Split-Path $rel))
    Copy-Item -LiteralPath $p -Destination $rel
    $records+=@{file=$f;sha256=(Get-FileHash -LiteralPath $rel).Hash}
}
$records|ConvertTo-Json|Set-Content "$dest/source-delivery.json"
Write-Output "Staged corresponding source and project patches under $dest."
