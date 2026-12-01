<# Check the packaged self-check against missing and corrupted renderer files without altering the package. #>
[CmdletBinding()]
param([Parameter(Mandatory)] [string] $Payload)
. "$PSScriptRoot/common.ps1"
$source = (Get-Item -LiteralPath $Payload).FullName
$work = New-Item -ItemType Directory -Path "$TabriloRoot/artifacts/tests/office-integrity-$([guid]::NewGuid().ToString('N'))"
$office = New-Item -ItemType Directory -Path "$work/tools/office/program" -Force
$qpdf = New-Item -ItemType Directory -Path "$work/tools/qpdf"
function Check([int] $expected) {
    $process = Start-Process "$work/Tabrilo.exe" -ArgumentList '--self-check' -Wait -PassThru -WindowStyle Hidden
    if ($process.ExitCode -ne $expected) { throw "Expected self-check $expected, got $($process.ExitCode)." }
}
# Hard links are only read. Corrupt bytes go into a separately created fixture.
foreach ($file in (Get-ChildItem -LiteralPath $source -File)) {
    $null = New-Item -ItemType HardLink -Path "$work/$($file.Name)" -Target $file.FullName
}
$null = New-Item -ItemType HardLink -Path "$qpdf/qpdf.exe" -Target "$source/tools/qpdf/qpdf.exe"
foreach ($file in 'soffice.com','mergedlo.dll') {
    $null = New-Item -ItemType HardLink -Path "$office/$file" -Target "$source/tools/office/program/$file"
}
Check 1
[IO.File]::WriteAllText("$office/soffice.bin", 'corrupted fixture')
Check 1
[IO.File]::Delete("$office/soffice.bin")
$null = New-Item -ItemType HardLink -Path "$office/soffice.bin" -Target "$source/tools/office/program/soffice.bin"
Check 0
# Remove just the test hard links. The original package keeps its links and bytes.
foreach ($file in (Get-ChildItem -LiteralPath $work.FullName -Recurse -File)) { [IO.File]::Delete($file.FullName) }
foreach ($directory in (Get-ChildItem -LiteralPath $work.FullName -Recurse -Directory | Sort-Object { $_.FullName.Length } -Descending)) {
    [IO.Directory]::Delete($directory.FullName)
}
[IO.Directory]::Delete($work.FullName)
Write-Output "PASS missing worker, corrupt worker and matching packaged worker: $source"
