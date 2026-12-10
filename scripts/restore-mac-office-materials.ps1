[CmdletBinding()]
param()
. "$PSScriptRoot/common.ps1"
$manifest=Get-Content -Raw (Join-Path $TabriloRoot 'packaging/licenses/LibreOffice-macos-sources.json') | ConvertFrom-Json
$output=(New-Item -ItemType Directory -Force -Path "$TabriloRoot/artifacts/materials/$($manifest.tag)").FullName
$records=foreach ($source in $manifest.sources) {
    if ($source.repo -cnotmatch '^LibreOffice/(core|help|dictionaries|translations)$' -or
        $source.revision -cnotmatch '^[a-f0-9]{40}$') { throw 'Invalid source identity.' }
    $repo = Join-Path $output "$($source.path).git"
    if (!(Test-Path -LiteralPath $repo)) { git init --bare -q $repo; if($LASTEXITCODE){throw 'git init failed'} }
    git -C $repo fetch --quiet --depth=1 --no-tags "https://github.com/$($source.repo).git" $source.revision
    if ($LASTEXITCODE -or (git -C $repo rev-parse FETCH_HEAD) -cne $source.revision) { throw 'Source revision mismatch.' }
    $archive = Join-Path $output "$($source.path)-$($source.revision).tar.gz"
    if (!(Test-Path -LiteralPath $archive)) {
        $part="$archive.$([guid]::NewGuid().ToString('N')).partial"
        git -C $repo archive --format=tar.gz "--prefix=$($source.path)/" "--output=$part" $source.revision
        if ($LASTEXITCODE) { throw 'Source archive failed.' }
        [IO.File]::Move($part,$archive,$false)
    }
    # GIT archive records the commit as a pax header in the tar stream.
    $file=[IO.File]::OpenRead($archive)
    $stream=[IO.Compression.GZipStream]::new($file,[IO.Compression.CompressionMode]::Decompress)
    try { $header=[byte[]]::new(1024); $stream.ReadExactly($header)
        if (![Text.Encoding]::ASCII.GetString($header,512,512).Contains("comment=$($source.revision)")) { throw 'Archive revision mismatch.' }
    } finally { $stream.Dispose(); $file.Dispose() }
    [ordered]@{path=$source.path;repo=$source.repo;revision=$source.revision;archive=[IO.Path]::GetFileName($archive);
        bytes=(Get-Item -LiteralPath $archive).Length;sha256=(Get-FileHash -LiteralPath $archive).Hash}
}
$records | ConvertTo-Json | Set-Content "$output/source-delivery.json"
Write-Output "Mac renderer corresponding source archives: $output"
