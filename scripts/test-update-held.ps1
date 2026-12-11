# One actual Explorer drop on an empty folder while the isolated updater is stalled.
[CmdletBinding()]
param([int]$AppPid,[string]$Work,[ValidateSet('checking','transferring')][string]$Phase)
$ErrorActionPreference='Stop'
if($env:RUNNER_ENVIRONMENT -ne 'github-hosted' -or $env:GITHUB_ACTIONS -ne 'true'){throw 'Use a disposable hosted desktop.'}
$app=Get-Process -Id $AppPid
if($app.Path -notmatch '\\Programs\\Tabrilo-Isolated-[a-f0-9]{12}\\versions\\[0-9.]+\\Tabrilo\.exe$'){throw 'Unexpected application identity.'}
$folder=(New-Item -ItemType Directory -Path (Join-Path $Work "held-$Phase")).FullName
$source=(New-Item -ItemType Directory -Path "$folder/source").FullName
$receiving=(New-Item -ItemType Directory -Path "$folder/receiving").FullName
$file=Join-Path $source 'sample.heic'
Copy-Item -LiteralPath 'tests/fixtures/color.heic' -Destination $file
$hash=(Get-FileHash $file).Hash
Add-Type -AssemblyName UIAutomationClient,UIAutomationTypes,System.Windows.Forms
Add-Type @"
using System;
using System.Runtime.InteropServices;
public static class HeldDrop {
 [StructLayout(LayoutKind.Sequential)] public struct Point {public int X,Y; public Point(int x,int y){X=x;Y=y;}}
 [DllImport("user32.dll")] public static extern bool SetCursorPos(int x,int y);
 [DllImport("user32.dll")] public static extern void mouse_event(uint f,uint x,uint y,uint d,UIntPtr e);
 [DllImport("user32.dll")] public static extern void keybd_event(byte k,byte s,uint f,UIntPtr e);
 [DllImport("user32.dll")] public static extern bool SetForegroundWindow(IntPtr w);
 [DllImport("user32.dll")] public static extern bool ShowWindow(IntPtr w,int command);
 [DllImport("user32.dll")] public static extern bool SetWindowPos(IntPtr w,IntPtr after,int x,int y,int width,int height,uint flags);
 [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(Point p);
 [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr h,uint flags);
 [DllImport("user32.dll")] public static extern bool SetProcessDPIAware();
}
"@
$null=[HeldDrop]::SetProcessDPIAware()
$screen=[Windows.Forms.Screen]::PrimaryScreen.WorkingArea
$shell=New-Object -ComObject Shell.Application
$owned=@()
function Wait-Until($condition){
 $watch=[Diagnostics.Stopwatch]::StartNew()
 do{ $value=& $condition;if($value){return $value};Start-Sleep -Milliseconds 100 }while($watch.Elapsed.TotalSeconds -lt 12)
 throw "Timed out waiting for $condition"
}
function Position($x,$y){$null=[HeldDrop]::SetCursorPos($x,$y);Start-Sleep -Milliseconds 150}
function RootAt($x,$y){[HeldDrop]::GetAncestor([HeldDrop]::WindowFromPoint([HeldDrop+Point]::new($x,$y)),2)}
function Arrange-ExplorerPair {
 # UI Automation can reactivate Settings. Raise just our two shell windows together,
 # then return them to the normal z-order before any mouse input or wheel appears.
 $width=[int]($screen.Width/2)
 foreach($after in -1,-2){
  foreach($window in $dst,$src){
   $left=if($window.HWND -eq $src.HWND){$screen.Left}else{$screen.Right-$width}
   if(![HeldDrop]::SetWindowPos([IntPtr]$window.HWND,[IntPtr]$after,$left,$screen.Top,$width,($screen.Height-32),0x50)){
    throw 'Could not position the two isolated Explorer windows.'
   }
  }
 }
 $null=[HeldDrop]::SetForegroundWindow([IntPtr]$src.HWND)
}
function Get-VisibleDropPoints {
 $items=$ui.FindAll([Windows.Automation.TreeScope]::Descendants,$listItems)
 $found=@($items|Where-Object {$_.Current.Name -in 'sample','sample.heic'})
 if($found.Count -ne 1 -or $found[0].Current.IsOffscreen){return}
 # A Details row can extend beyond the visible columns. Start inside the file name.
 $box=$found[0].Current.BoundingRectangle
 if($box.IsEmpty -or $box.Width -lt 8 -or $box.Height -lt 4){return}
 $x=[int]($box.Left+[Math]::Min(42.0,$box.Width/2));$y=[int]($box.Top+$box.Height/2)
 $dx=[int]($dst.Left+$dst.Width*0.85);$dy=[int]($dst.Top+$dst.Height*0.68)
 $from=RootAt $x $y
 $to=RootAt $dx $dy
 if($from -eq $src.HWND -and $to -eq $dst.HWND){
  return [pscustomobject]@{x=$x;y=$y;dx=$dx;dy=$dy}
 }
 $geometry="Source $x,$y ($from/$($src.HWND)) receiver $dx,$dy ($to/$($dst.HWND))"
 if($script:lastGeometry -ne $geometry){Write-Host $geometry;$script:lastGeometry=$geometry}
}
try {
 foreach($dir in $source,$receiving){
  Start-Process explorer.exe -ArgumentList ('/n,"'+$dir+'"') -WindowStyle Hidden
  $w=Wait-Until { $matches=@($shell.Windows()|Where-Object {$_.Document.Folder.Self.Path -eq $dir});if($matches.Count -eq 1){$matches[0]} }
  $owned+= $w
  $null=[HeldDrop]::ShowWindow([IntPtr]$w.HWND,9)
  $w.Visible=$true;$w.Document.CurrentViewMode=4
 }
 $src,$dst=$owned
 if($src.HWND -eq $dst.HWND){throw 'Explorer did not open independent windows.'}
 $ui=[Windows.Automation.AutomationElement]::FromHandle([IntPtr]$src.HWND)
 $listItems=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ControlTypeProperty,[Windows.Automation.ControlType]::ListItem)
 Arrange-ExplorerPair
 $null=Wait-Until {Get-VisibleDropPoints}
 Write-Output "Both $Phase shell targets visible."
 if($Phase -eq 'checking'){
  # Signal only after both windows exist. The app writes checking on the new feed request.
  $marker=Join-Path $Work 'isolated-feed/checking'
  if(Test-Path -LiteralPath $marker){throw 'Stale feed request.'}
  $null=New-Item -ItemType File -Path "$folder/ready"
  Wait-Until {Test-Path -LiteralPath $marker} | Out-Null
 }
 Arrange-ExplorerPair
 $points=Wait-Until {Get-VisibleDropPoints}
 $x,$y,$dx,$dy=$points.x,$points.y,$points.dx,$points.dy
 Write-Output "Dragging during $Phase from $x,$y to receiving folder at $dx,$dy."
 Position $x $y
 if((RootAt $x $y) -ne $src.HWND -or (RootAt $dx $dy) -ne $dst.HWND){throw 'Explorer source or receiving content is occluded.'}
 [HeldDrop]::mouse_event(2,0,0,0,[UIntPtr]::Zero)
 try {
  Position ($x+18) ($y+8);Position ($x+36) ($y+24)
  [HeldDrop]::keybd_event(160,0,0,[UIntPtr]::Zero);Start-Sleep -Milliseconds 80;[HeldDrop]::keybd_event(160,0,2,[UIntPtr]::Zero)
  $query=[Windows.Automation.AndCondition]::new([Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::ProcessIdProperty,$AppPid),
    [Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,'Tabrilo actions'))
  $wheel=Wait-Until {[Windows.Automation.AutomationElement]::RootElement.FindFirst([Windows.Automation.TreeScope]::Children,$query)}
  $jpg=[Windows.Automation.PropertyCondition]::new([Windows.Automation.AutomationElement]::NameProperty,'JPG')
  $null=Wait-Until { $wheel.FindFirst([Windows.Automation.TreeScope]::Descendants,$jpg) }
  Write-Output "Wheel acquired the actual Explorer file during $Phase."
  if($wheel.Current.BoundingRectangle.Contains($dx,$dy)){throw 'Receiving point falls inside the wheel.'}
  Position $dx $dy
 }finally{[HeldDrop]::mouse_event(4,0,0,0,[UIntPtr]::Zero)}
 Start-Sleep -Milliseconds 700
 Wait-Until { $null -eq [Windows.Automation.AutomationElement]::RootElement.FindFirst([Windows.Automation.TreeScope]::Children,$query) } | Out-Null
 if((Get-FileHash $file).Hash -cne $hash -or @(Get-ChildItem $receiving -Force).Count -or @(Get-ChildItem $source -Force).Count -ne 1){throw 'Acquired outside release changed files.'}
 Write-Output "PASS $Phase. Real receiving directory empty, no output, source SHA-256 $hash."
}finally{
 foreach($w in $owned){if($w.Document.Folder.Self.Path -in $source,$receiving){$w.Quit()}}
 $null=[HeldDrop]::SetForegroundWindow($app.MainWindowHandle)
}
