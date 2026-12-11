[CmdletBinding()]
param([Parameter(Mandatory)][string]$Before,[Parameter(Mandatory)][string]$After,[Parameter(Mandatory)][string]$Output)
. "$PSScriptRoot/common.ps1"
$beforeRoot=(Resolve-Path -LiteralPath $Before).Path
$afterRoot=(Resolve-Path -LiteralPath $After).Path
$bin="$TabriloRoot/tests/windows/Tabrilo.DesktopTests/bin/Release/net10.0-windows10.0.19041.0/win-x64"
if (!(Test-Path -LiteralPath "$bin/Tabrilo.DesktopTests.dll")) { throw 'Build the Release test driver first.' }
$directory=(New-Item -ItemType Directory -Force -Path $Output).FullName
$scratch=[IO.Path]::Combine($directory, "probe-"+[guid]::NewGuid().ToString("N"))
$stage=New-Item -ItemType Directory -Path $scratch
try {
    $env:DOTNET_ROOT = Split-Path (Get-TabriloDotnet)
    Copy-Item -Path "$bin/*" -Destination $stage.FullName -Recurse
    foreach($row in @(@('before',$beforeRoot),@('after',$afterRoot))) {
        foreach($file in 'Tabrilo.dll','Tabrilo.Core.dll','Tabrilo.Processing.dll') {
            Copy-Item -LiteralPath "$($row[1])/$file" -Destination "$stage/$file" -Force
        }
        $folder=Join-Path $directory $row[0]
        & "$stage/Tabrilo.DesktopTests.exe" --glass-scene $folder
        if($LASTEXITCODE){throw 'Composited scene capture failed.'}
        $data=Get-Content -Raw "$folder/scenes.json"|ConvertFrom-Json
        if($data.dllSHA256 -ne (Get-FileHash "$($row[1])/Tabrilo.dll").Hash){throw 'Wrong application DLL loaded.'}
    }
} finally {
    $actual=(Resolve-Path -LiteralPath $scratch).Path
    if ($actual -ceq $scratch -and [IO.Path]::GetDirectoryName($actual) -ceq $directory) {
        Remove-Item -LiteralPath $actual -Recurse -Force
    }
}
