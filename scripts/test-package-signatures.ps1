[CmdletBinding()]
param([Parameter(Mandatory)][string]$Review,[string]$Output = "signature-test.json")
. "$PSScriptRoot/common.ps1"
$r=Get-Content -Raw -LiteralPath $Review|ConvertFrom-Json
$v=$r.identity.version
if($r.identity.channel -cne 'local' -or $r.identity.os -cne 'windows' -or $r.identity.flavor -cne 'office'){throw 'Expected an unconfigured full review package.'}
$asset="Tabrilo-$v-win-x64-Setup.exe"
$f=Get-Item -LiteralPath (Join-Path (Split-Path $Review) $asset)
$hash=(Get-FileHash -LiteralPath $f.FullName).Hash
if($hash -cne $r.sha256 -or $f.VersionInfo.ProductVersion -cne $v){throw 'Reviewed Setup mismatch.'}
$packages=Join-Path $TabriloRoot '.nuget/packages'
$null=[Reflection.Assembly]::LoadFrom("$packages/netsparkleupdater.chaos.nacl/0.9.4/lib/net10.0/Chaos.NaCl.dll")
$null=[Reflection.Assembly]::LoadFrom("$packages/netsparkleupdater.sparkleupdater/3.1.0/lib/net10.0/NetSparkle.dll")
$seed=[Security.Cryptography.RandomNumberGenerator]::GetBytes(32)
[byte[]]$public=$null; [byte[]]$secret=$null
try {
    [Chaos.NaCl.Ed25519]::KeyPairFromSeed([ref]$public,[ref]$secret,$seed)
    $pub=[Convert]::ToBase64String($public)
    $check=[NetSparkleUpdater.SignatureVerifiers.Ed25519Checker]::new([NetSparkleUpdater.Enums.SecurityMode]::Strict,$pub,$null,$false,8192)
    $sig=[Convert]::ToBase64String([Chaos.NaCl.Ed25519]::Sign([IO.File]::ReadAllBytes($f.FullName),$secret))
    if($check.VerifySignatureOfFile($sig,$f.FullName).ToString() -cne 'Valid'){throw 'Invalid installer signature.'}
    $url="https://release.invalid/v$v/$asset"
    $xml=@"
<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel><item>
<sparkle:channel>isolated-test</sparkle:channel><sparkle:minimumSystemVersion>10.0.19041</sparkle:minimumSystemVersion>
<enclosure url="$url" length="$($f.Length)" flavor="office" sha256="$hash" sparkle:os="windows-x64" sparkle:version="$v" sparkle:edSignature="$sig" />
</item></channel></rss>
"@
    $bytes=[Text.Encoding]::UTF8.GetBytes($xml)
    $fsig=[Convert]::ToBase64String([Chaos.NaCl.Ed25519]::Sign($bytes,$secret))
    if($check.VerifySignature($fsig,$bytes).ToString() -cne 'Valid'){throw 'Invalid feed signature.'}
    $digest=[Convert]::ToHexString([Security.Cryptography.SHA256]::HashData($bytes))
    $feedPath=Join-Path (Split-Path -Parent ($ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Output))) 'test-feed.xml'
    $stream=[IO.File]::Open($feedPath,[IO.FileMode]::CreateNew)
    try { $stream.Write($bytes) } finally { $stream.Dispose() }
    $bytes[0]=$bytes[0] -bxor 1
    if($check.VerifySignature($fsig,$bytes).ToString() -ceq 'Valid'){throw 'Changed feed verified.'}
    [ordered]@{purpose='native-signature-rehearsal';identity=$r.identity;channel='isolated-test';url=$url;feedSHA256=$digest
        assetSHA256=$hash;publicKey=$pub;feedSignature=$fsig;installerSignature=$sig;publisherStatus=(Get-AuthenticodeSignature -LiteralPath $f.FullName).Status.ToString()
    }|ConvertTo-Json -Depth 3|Set-Content $Output
} finally { if($secret){[Array]::Clear($secret)};[Array]::Clear($seed) }
