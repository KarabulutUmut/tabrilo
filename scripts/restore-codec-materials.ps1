[CmdletBinding()]
param()
. "$PSScriptRoot/common.ps1"
$m=Get-Content -Raw "$TabriloRoot/packaging/licenses/Magick-Native-sources.json"|ConvertFrom-Json
$dest=(New-Item -ItemType Directory -Force "$TabriloRoot/artifacts/materials/magick-$($m.nativeVersion)").FullName
$rows=@($m.delegateSources)+@(
    @{name='Magick.Native';url='https://github.com/dlemstra/Magick.Native';revision=$m.commit},
    @{name='ImageMagick';url='https://github.com/ImageMagick/ImageMagick';revision=$m.imageMagickCommit},
    @{name='Dependencies';url='https://github.com/ImageMagick/Dependencies';revision=$m.dependenciesCommit})
$records=foreach($s in $rows) {
    if($s.name -cnotmatch '^[A-Za-z0-9.-]+$' -or $s.name.StartsWith('.') -or
       $s.url -cnotmatch '^https://github\.com/(?:ImageMagick|dlemstra)/[A-Za-z0-9.-]+$' -or
       $s.revision -cnotmatch '^[a-f0-9]{40}$') {throw 'Invalid source identity.'}
    $name="$($s.name)-$($s.revision).tar.gz"
    $archive=Join-Path $dest $name
    if(!(Test-Path -LiteralPath $archive)) {
        $repo=Join-Path $dest "$($s.name).git"
        git init -q --bare $repo
        git -C $repo fetch --quiet --depth=1 --no-tags $s.url $s.revision
        if($LASTEXITCODE -or (git -C $repo rev-parse FETCH_HEAD) -cne $s.revision){throw "Cannot verify $($s.name)."}
        $part="$archive.$([guid]::NewGuid().ToString('N')).partial"
        git -C $repo archive --format=tar.gz "--prefix=$($s.name)/" "--output=$part" $s.revision
        if($LASTEXITCODE){throw 'Source archive failed.'}
        [IO.File]::Move($part,$archive,$false)
    }
    $f=[IO.File]::OpenRead($archive);$z=[IO.Compression.GZipStream]::new($f,[IO.Compression.CompressionMode]::Decompress)
    try{$h=[byte[]]::new(1024);$z.ReadExactly($h);if(![Text.Encoding]::ASCII.GetString($h,512,512).Contains("comment=$($s.revision)")){throw 'Wrong source archive.'}}finally{$z.Dispose();$f.Dispose()}
    [ordered]@{file=$name;source=$s.url;revision=$s.revision;sha256=(Get-FileHash $archive).Hash}
}
foreach($a in $m.inputs){
    $path=Join-Path $dest $a.name
    if(!(Test-Path -LiteralPath $path)){
        $part="$path.$([guid]::NewGuid().ToString('N')).partial"
        curl.exe --fail --silent --show-error --location --retry 2 --proto '=https' --proto-redir '=https' --output $part $a.url
        if($LASTEXITCODE -or (Get-FileHash $part).Hash -ne $a.sha256){throw 'Invalid replacement build input.'}
        [IO.File]::Move($part,$path,$false)
    }
    if((Get-FileHash $path).Hash -ne $a.sha256){throw 'Changed replacement build input.'}
    $records+=@{file=$a.name;source=$a.url;sha256=$a.sha256}
}
$records|ConvertTo-Json|Set-Content "$dest/source-delivery.json"
