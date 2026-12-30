# Makes the package for the Microsoft Store from a finished MarGibFiles.exe. The Store signs it, so no certificate is needed.
#   powershell -ExecutionPolicy Bypass -File Store\make-package.ps1 -Exe publish\ultra-portable\MarGibFiles.exe -Out C:\Temp\store
# Out\layout can be tried without the Store, with the developer mode of Windows turned on:
#   Add-AppxPackage -Register C:\Temp\store\layout\AppxManifest.xml
# Name, Publisher and PublisherName come from Partner Center, page "Product identity". They are public and never change.
param(
    [Parameter(Mandatory)][string]$Exe,
    [Parameter(Mandatory)][string]$Out,
    [string]$Name = 'MarGib.MarGibFiles',
    [string]$Publisher = 'CN=5695FABD-C566-44CA-A3F6-FD999B165D39',
    [string]$PublisherName = 'MarGib',
    # Folder bin\...\x64 of the Windows SDK or of the NuGet package Microsoft.Windows.SDK.BuildTools. Without it only the layout is made.
    [string]$Tools
)

$ErrorActionPreference = 'Stop'
$source = Split-Path $PSScriptRoot
$layout = Join-Path $Out 'layout'
if (Test-Path $layout) { throw "$layout already exists" }
[void][IO.Directory]::CreateDirectory((Join-Path $layout 'Assets'))
$layout = (Resolve-Path $layout).Path

Copy-Item $Exe (Join-Path $layout 'MarGibFiles.exe')
if (Test-Path "$Exe.config") { Copy-Item "$Exe.config" (Join-Path $layout 'MarGibFiles.exe.config') }
Copy-Item (Join-Path $PSScriptRoot 'Assets/*') (Join-Path $layout 'Assets')
Copy-Item (Join-Path $source '../LICENSE') (Join-Path $layout 'LICENSE.txt')
Copy-Item (Join-Path $source 'Archives/licences.txt') (Join-Path $layout 'licences.txt')

# The program for archives lies beside, so that nothing that runs is ever written to the disk
$packed = [IO.File]::OpenRead((Join-Path $source 'Archives/read-archive.gz'))
$unpacked = New-Object IO.Compression.GZipStream($packed, [IO.Compression.CompressionMode]::Decompress)
$file = [IO.File]::Create((Join-Path $layout 'read-archive.exe'))
try { $unpacked.CopyTo($file) } finally { $file.Dispose(); $unpacked.Dispose() }

# The fourth part of the number belongs to the Store
$version = [Reflection.AssemblyName]::GetAssemblyName((Resolve-Path $Exe).Path).Version.ToString(3) + '.0'
$manifest = [IO.File]::ReadAllText((Join-Path $PSScriptRoot 'AppxManifest.xml'))
$values = @{ Name = $Name; Publisher = $Publisher; PublisherName = $PublisherName; Version = $version }
foreach ($key in $values.Keys) { $manifest = $manifest.Replace('$' + $key + '$', [Security.SecurityElement]::Escape($values[$key])) }
[IO.File]::WriteAllText((Join-Path $layout 'AppxManifest.xml'), $manifest)
Write-Output "Layout: $layout, version $version"
if (-not $Tools) { return }

function Invoke-Tool([string]$tool) {
    & (Join-Path $Tools $tool) @args | Out-Null
    if ($LASTEXITCODE -ne 0) { throw "$tool ended with $LASTEXITCODE" }
}
# The index of pictures: which one is for which size and scale of the screen
$config = Join-Path $Out 'priconfig.xml'
Invoke-Tool makepri.exe createconfig /cf $config /dq en-US /o
Invoke-Tool makepri.exe new /pr $layout /cf $config /mn (Join-Path $layout 'AppxManifest.xml') /of (Join-Path $layout 'resources.pri') /o
$package = Join-Path $Out "MarGibFiles-$version.msix"
Invoke-Tool makeappx.exe pack /d $layout /p $package /o
Write-Output "Package: $package"
