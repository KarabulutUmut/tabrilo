[CmdletBinding()]
param([Parameter(Mandatory)][string]$Payload,[Parameter(Mandatory)][string]$Output)
. "$PSScriptRoot/common.ps1"
$payloadPath=(Resolve-Path -LiteralPath $Payload).Path
$m=Get-Content -Raw "$payloadPath/licenses/components.json"|ConvertFrom-Json -AsHashtable
$rows=@(foreach($id in @($m.nuget.Keys|Where-Object {$_ -like 'microsoft.windowsappsdk.*'}|Sort-Object)) {
    $package=(Resolve-Path ".nuget/packages/$id/$($m.nuget[$id].version)").Path
    foreach($group in @(Get-ChildItem -LiteralPath $package -Recurse -File |
        Where-Object Extension -in '.dll','.pri','.winmd' |Group-Object Name)) {
        $target=Join-Path $payloadPath $group.Name
        if (!(Test-Path -LiteralPath $target -PathType Leaf)) {continue}
        $hash=(Get-FileHash -LiteralPath $target).Hash
        $matches=@($group.Group|Where-Object {$_.Length -eq (Get-Item -LiteralPath $target).Length -and
            (Get-FileHash -LiteralPath $_.FullName).Hash -eq $hash}|ForEach-Object {[IO.Path]::GetRelativePath($package,$_.FullName)})
        if (!$matches.Count) {throw "No matching NuGet asset for $id/$($group.Name)"}
        [ordered]@{package=$id;version=$m.nuget[$id].version;file=$group.Name;sha256=$hash;packagePaths=$matches}
    }
})
foreach($name in 'Microsoft.UI.dll','Microsoft.UI.pri','Microsoft.UI.Composition.OSSupport.dll','Microsoft.InteractiveExperiences.Projection.dll') {
    if($name -notin $rows.file){throw "Missing required Windows App SDK component $name"}
}
$rows|ConvertTo-Json -Depth 4|Set-Content -LiteralPath $Output
Write-Output "Matched $($rows.Count) deployed Windows App SDK files to locked NuGet assets."
