[CmdletBinding()]
param(
    [Parameter(Mandatory)][string]$Version,
    [Parameter(Mandatory)][string]$OutputDirectory,
    [string]$Source = 'client/build/windows/x64/runner/Release'
)
$ErrorActionPreference = 'Stop'
$sourcePath = (Resolve-Path -LiteralPath $Source).Path
$output = (New-Item -ItemType Directory -Force -Path $OutputDirectory).FullName
$bundle = Join-Path $output ('bundle-' + [guid]::NewGuid())
$archive = Join-Path $output 'KitchenTable-Windows-x64.zip'
if (Test-Path -LiteralPath $archive) { throw "Archive already exists: $archive" }

$vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio/Installer/vswhere.exe'
$vs = & $vswhere -latest -products '*' -requires Microsoft.VisualStudio.Component.VC.Tools.x86.x64 -property installationPath
if (!$vs) { throw 'Visual Studio C++ toolchain not found' }
$runtime = Get-ChildItem -Path "$vs/VC/Redist/MSVC/*/x64/Microsoft.VC*.CRT" -Directory |
    Where-Object { $_.Parent.Parent.Name -as [version] } |
    Sort-Object { [version]$_.Parent.Parent.Name } -Descending | Select-Object -First 1
if (!$runtime) { throw 'Missing x64 Visual C++ runtime' }

New-Item -ItemType Directory -Path $bundle | Out-Null
Copy-Item -LiteralPath (Join-Path $sourcePath 'kitchentable.exe') -Destination $bundle
Copy-Item -LiteralPath (Join-Path $sourcePath 'KitchenTable.Apply.exe') -Destination $bundle
Copy-Item -Path "$sourcePath/*.dll" -Destination $bundle
Copy-Item -LiteralPath (Join-Path $sourcePath 'data') -Destination $bundle -Recurse
Copy-Item -Path "$($runtime.FullName)/*.dll" -Destination $bundle
$required = @('kitchentable.exe', 'KitchenTable.Apply.exe', 'flutter_windows.dll', 'flutter_local_notifications_windows.dll', 'data/app.so', 'data/icudtl.dat',
    'data/flutter_assets/AssetManifest.bin', 'msvcp140.dll', 'vcruntime140.dll', 'vcruntime140_1.dll')
foreach ($entry in $required) {
    $file = Get-Item -LiteralPath (Join-Path $bundle $entry)
    if (!$file.Length) { throw "Empty package entry: $entry" }
}
$exe = Join-Path $bundle 'kitchentable.exe'
$info = (Get-Item -LiteralPath $exe).VersionInfo
if ("$($info.FileMajorPart).$($info.FileMinorPart).$($info.FileBuildPart)" -ne $Version) {
    throw "Unexpected Windows version: $($info.FileVersion)"
}
$bytes = [IO.File]::ReadAllBytes($exe)
$pe = [BitConverter]::ToInt32($bytes, 60)
if ([BitConverter]::ToUInt16($bytes, $pe + 4) -ne 0x8664) { throw 'Expected an x64 executable' }
[IO.Compression.ZipFile]::CreateFromDirectory($bundle, $archive)
Get-FileHash -LiteralPath $archive -Algorithm SHA256
