<# Run the updater on a new small NTFS image on a disposable Windows CI runner. #>
. "$PSScriptRoot/common.ps1"
if ($env:GITHUB_ACTIONS -ne 'true' -or $env:RUNNER_ENVIRONMENT -ne 'github-hosted') {
    throw 'This disk-image test requires a disposable GitHub-hosted runner.'
}
$directory = [IO.Directory]::CreateTempSubdirectory('Tabrilo-update-space-')
$image = Join-Path $directory.FullName 'test.vhd'
$instructions = Join-Path $directory.FullName 'create.txt'
$mounted = $false
try {
    [IO.File]::WriteAllText($instructions, "create vdisk file=""$image"" maximum=96 type=expandable", [Text.Encoding]::ASCII)
    & "$env:SystemRoot/System32/diskpart.exe" /s $instructions
    if ($LASTEXITCODE -or !(Test-Path -LiteralPath $image -PathType Leaf)) { throw 'Could not create the empty test image.' }
    $attachment = Mount-DiskImage -ImagePath $image -NoDriveLetter -PassThru -ErrorAction Stop
    $mounted = $true
    $disk = $attachment | Get-Disk -ErrorAction Stop
    if (@($disk).Count -ne 1 -or $disk.IsBoot -or $disk.IsSystem -or $disk.PartitionStyle -ne 'RAW' -or
        $disk.Size -gt 100MB -or $disk.Size -lt 90MB) { throw 'Unexpected disk returned for the new image.' }
    $partition = $disk | Initialize-Disk -PartitionStyle MBR -PassThru | New-Partition -UseMaximumSize -AssignDriveLetter
    $volume = $partition | Format-Volume -FileSystem NTFS -NewFileSystemLabel 'TabriloSpaceTest' -Confirm:$false
    if (!$volume.DriveLetter -or $volume.Size -gt 100MB) { throw 'Could not mount the bounded test volume.' }
    $env:TABRILO_TEST_SMALL_VOLUME = "$($volume.DriveLetter):\"
    Invoke-TabriloDotnet @('run','--project',$TabriloProjects.Tests,'-c','Release','--no-build','--','--update-trust')
} finally {
    $env:TABRILO_TEST_SMALL_VOLUME = $null
    if ($mounted) { Dismount-DiskImage -ImagePath $image -ErrorAction Stop }
    [IO.File]::Delete($instructions)
    [IO.File]::Delete($image)
    $directory.Delete()
}
