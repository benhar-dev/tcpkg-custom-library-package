# Copies an installed library from Managed Libraries into src\library and writes src\tools\libraryinfo.ps1.
#
# First install your .library once in XAE (PLC > Library Repository > Install, or References > Library
# repository > Install). XAE then creates <Company>\<Title>\<Version> under Managed Libraries with four files:
# your .library plus browsercache, dependencies and projectinfo. XAE needs all four, so the package ships them all.
#
# Usage, with the values the Library Repository shows (Company, Title, Version):
#   powershell -ExecutionPolicy Bypass -File scripts\collect-library.ps1 -Vendor 'My Company' -Name 'My Custom Library' -Version 1.2.3
param(
    [Parameter(Mandatory)][string]$Vendor,
    [Parameter(Mandatory)][string]$Name,
    [Parameter(Mandatory)][string]$Version
)
$ErrorActionPreference = 'Stop'
$repo = Split-Path -Parent $PSScriptRoot
$manLibPath = Join-Path $env:ALLUSERSPROFILE 'Beckhoff\TwinCAT\PlcEngineering\Managed Libraries'
$installed = Join-Path $manLibPath "$Vendor\$Name\$Version"
if (-not (Test-Path (Join-Path $installed 'projectinfo'))) {
    throw "Not found: $installed. Install the library in XAE first, and check Company, Title and Version."
}

$dest = Join-Path $repo 'src\library'
if (Test-Path $dest) { Remove-Item (Join-Path $dest '*') -Recurse -Force } else { New-Item -ItemType Directory $dest | Out-Null }
Copy-Item (Join-Path $installed '*') $dest
Get-ChildItem $dest -Name

@"
# Which library this package installs. scripts\collect-library.ps1 writes this file; don't edit it by hand.
# The three values are the folder names XAE used under Managed Libraries: <Company>\<Title>\<Version>.
`$LibraryVendor  = '$($Vendor -replace "'", "''")'
`$LibraryName    = '$($Name -replace "'", "''")'
`$LibraryVersion = '$Version'
"@ | Set-Content (Join-Path $repo 'src\tools\libraryinfo.ps1') -Encoding ascii

Write-Host "Done. Set <version> in the .nuspec to match ($Version) before packing."
