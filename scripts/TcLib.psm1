# TcLib.psm1: release a TwinCAT PLC library as a signed TcPkg package with a few commands.
#
#   Import-Module .\scripts\TcLib.psm1
#   Get-TcLib                                   # what the library is, and what it depends on
#   Set-TcLibVersion -Bump patch                # or minor / major / -Version 1.4.0
#   Set-TcLibDependency mobject-core 0.10.3     # depend on 0.10.3 or any later compatible version
#   Publish-TcLib -Push                         # build, install, package, sign, push
#   New-TcReleaseSet MyRelease 2026.12.0 @{ 'MyCompany.Lib.A' = '1.2.3' }
#
# Settings live in tclib.json next to the repo (see the README, "Release tool"). Windows PowerShell 5.1
# with TwinCAT XAE installed; building needs an STA shell (powershell.exe is STA by default).

Set-StrictMode -Version 2.0
$ErrorActionPreference = 'Stop'

#region config and project file helpers

function Find-TcLibConfig([string]$Config) {
    if ($Config) { return (Resolve-Path $Config).Path }
    $dir = (Get-Location).Path
    while ($dir) {
        $p = Join-Path $dir 'tclib.json'
        if (Test-Path $p) { return $p }
        $dir = Split-Path $dir -Parent
    }
    throw 'tclib.json not found here or in a parent folder. Pass -Config.'
}

function Read-TcLibConfig([string]$Config) {
    $path = Find-TcLibConfig $Config
    $c = Get-Content $path -Raw | ConvertFrom-Json
    $root = Split-Path $path -Parent
    $resolve = { param($p) if ([IO.Path]::IsPathRooted($p)) { $p } else { Join-Path $root $p } }
    foreach ($k in 'project', 'solution', 'nuspec') {
        if ($null -eq $c.PSObject.Properties[$k]) { throw "tclib.json: '$k' is missing" }
    }
    [pscustomobject]@{
        Path     = $path
        Root     = $root
        Raw      = $c
        Project  = & $resolve $c.project
        Solution = & $resolve $c.solution
        Nuspec   = & $resolve $c.nuspec
        Output   = & $resolve $(if ($null -ne $c.PSObject.Properties["output"]) { $c.output } else { 'out' })
        Format   = Resolve-TcLibFormat (Get-ConfigValue $c 'format' 'source')
    }
}

# "source" ships the .library (anyone can open the code); "compiled" ships the .compiled-library (code can't be opened).
function Resolve-TcLibFormat([string]$format) {
    if ($format -notin 'source', 'compiled') { throw "tclib.json: 'format' is '$format'; use 'source' or 'compiled'" }
    $format.ToLowerInvariant()
}

function Save-TcLibConfig($cfg) {
    $json = $cfg.Raw | ConvertTo-Json -Depth 10
    [IO.File]::WriteAllText($cfg.Path, $json + "`r`n", (New-Object Text.UTF8Encoding($false)))
}

function Get-ConfigValue($obj, [string]$name, $default = $null) {
    if ($obj -and ($null -ne $obj.PSObject.Properties[$name])) { return $obj.$name }
    $default
}

# Read and write project files as text, keeping their encoding and line endings: XAE diffs stay small.
function Read-TextFile([string]$path) {
    $bytes = [IO.File]::ReadAllBytes($path)
    $bom = $bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF
    [pscustomobject]@{ Text = [Text.Encoding]::UTF8.GetString($bytes, $(if ($bom) { 3 } else { 0 }), $bytes.Length - $(if ($bom) { 3 } else { 0 })); Bom = $bom }
}

function Write-TextFile([string]$path, [string]$text, [bool]$bom) {
    [IO.File]::WriteAllText($path, $text, (New-Object Text.UTF8Encoding($bom)))
}

function Get-Eol([string]$text) { if ($text -match "`r`n") { "`r`n" } else { "`n" } }

function Get-TagValue([string]$text, [string]$tag) {
    $m = [regex]::Match($text, "<$tag>([^<]*)</$tag>")
    if ($m.Success) { $m.Groups[1].Value } else { $null }
}

#endregion

#region versions

function ConvertTo-TcVersion([string]$v) {
    if ($v -notmatch '^(\d+)\.(\d+)\.(\d+)$') { throw "Version '$v' must be MAJOR.MINOR.PATCH (three numbers)" }
    $parts = [int[]]@($Matches[1], $Matches[2], $Matches[3])
    if ($parts | Where-Object { $_ -gt 999 }) { throw "Version '$v': each part must be 999 or less" }
    [pscustomobject]@{ Major = $parts[0]; Minor = $parts[1]; Patch = $parts[2]; Text = $v; Number = $parts[0] * 1000000 + $parts[1] * 1000 + $parts[2] }
}

# The first version that may break compatibility with $v: the next major, or for 0.x the next minor
# (the usual semantic-versioning rule; a 0.x library promises nothing across minors).
function Get-NextBreakingVersion([string]$v) {
    $t = ConvertTo-TcVersion $v
    if ($t.Major -gt 0) { "$($t.Major + 1).0.0" } else { "0.$($t.Minor + 1).0" }
}

#endregion

#region reading the library project

function Get-TcLib {
    <#
    .SYNOPSIS
    Shows the library's company, title and version, and its references to other libraries.
    #>
    [CmdletBinding()] param([string]$Config)
    $cfg = Read-TcLibConfig $Config
    $t = (Read-TextFile $cfg.Project).Text
    $refs = @()
    foreach ($m in [regex]::Matches($t, '<PlaceholderReference Include="([^"]+)">\s*<DefaultResolution>([^,<]+), ([^ <]+) \(([^)<]*)\)</DefaultResolution>\s*<Namespace>([^<]*)</Namespace>')) {
        $refs += [pscustomobject]@{ Name = $m.Groups[1].Value; Kind = 'placeholder'; Library = $m.Groups[2].Value; Version = $m.Groups[3].Value; Company = $m.Groups[4].Value; Namespace = $m.Groups[5].Value }
    }
    foreach ($m in [regex]::Matches($t, '<LibraryReference Include="([^,"]+),([^,"]+),([^"]+)">\s*<Namespace>([^<]*)</Namespace>')) {
        $refs += [pscustomobject]@{ Name = $m.Groups[1].Value; Kind = 'fixed'; Library = $m.Groups[1].Value; Version = $m.Groups[2].Value; Company = $m.Groups[3].Value; Namespace = $m.Groups[4].Value }
    }
    $deps = Get-ConfigValue $cfg.Raw 'dependencies'
    foreach ($r in $refs) {
        $d = Get-ConfigValue $deps $r.Library
        $r | Add-Member NoteProperty PackageId (Get-ConfigValue $d 'packageId')
        $r | Add-Member NoteProperty Range (Get-ConfigValue $d 'range')
    }
    [pscustomobject]@{
        Company    = Get-TagValue $t 'Company'
        Title      = Get-TagValue $t 'Title'
        Version    = Get-TagValue $t 'ProjectVersion'
        Namespace  = Get-TagValue $t 'DefaultNamespace'
        PackageId  = Get-ConfigValue $cfg.Raw 'packageId'
        References = $refs
    }
}

#endregion

#region generated GVLs (version constants and dependency guards)

function Get-GvlFolder($cfg) { Join-Path (Split-Path $cfg.Project -Parent) 'TcLib' }

# Writes a GVL (or, with -Implementation, a POU) into the project's TcLib folder and makes sure the
# .plcproj compiles it.
function Write-TcLibGvl($cfg, [string]$name, [string]$declaration, [string]$Implementation) {
    $dir = Get-GvlFolder $cfg
    if (-not (Test-Path $dir)) { [void](New-Item -ItemType Directory $dir) }
    $ext = if ($Implementation) { 'TcPOU' } else { 'TcGVL' }
    $file = Join-Path $dir "$name.$ext"
    $id = "{$([guid]::NewGuid())}"
    if (Test-Path $file) {
        $old = (Read-TextFile $file).Text
        $m = [regex]::Match($old, 'Id="(\{[^}]+\})"')
        if ($m.Success) { $id = $m.Groups[1].Value }
    }
    $decl = $declaration -replace "`r?`n", "`r`n"
    $body = if ($Implementation) {
        "  <POU Name=`"$name`" Id=`"$id`" SpecialFunc=`"None`">`r`n    <Declaration><![CDATA[$decl]]></Declaration>`r`n    <Implementation>`r`n      <ST><![CDATA[$Implementation]]></ST>`r`n    </Implementation>`r`n  </POU>"
    } else {
        "  <GVL Name=`"$name`" Id=`"$id`">`r`n    <Declaration><![CDATA[$decl]]></Declaration>`r`n  </GVL>"
    }
    $xml = "<?xml version=`"1.0`" encoding=`"utf-8`"?>`r`n<TcPlcObject Version=`"1.1.0.1`">`r`n$body`r`n</TcPlcObject>"
    Write-TextFile $file $xml $true

    $p = Read-TextFile $cfg.Project
    $t = $p.Text; $eol = Get-Eol $t
    $include = "TcLib\$name.$ext"
    $changed = $false
    if ($t -notmatch [regex]::Escape("<Folder Include=`"TcLib`" />")) {
        $t = [regex]::Replace($t, '(<ItemGroup>\s*)(<Folder Include=)', "`$1<Folder Include=`"TcLib`" />$eol    `$2", 1)
        if ($t -notmatch [regex]::Escape("<Folder Include=`"TcLib`" />")) {
            $t = [regex]::Replace($t, '(\s*)(<ProjectExtensions>)', "$eol  <ItemGroup>$eol    <Folder Include=`"TcLib`" />$eol  </ItemGroup>`$1`$2", 1)
        }
        $changed = $true
    }
    if ($t -notmatch [regex]::Escape("<Compile Include=`"$include`">")) {
        $entry = "<Compile Include=`"$include`">$eol      <SubType>Code</SubType>$eol    </Compile>$eol    "
        $t = [regex]::Replace($t, '(<ItemGroup>\s*)(<Compile Include=)', "`$1$entry`$2", 1)
        if ($t -notmatch [regex]::Escape("<Compile Include=`"$include`">")) {
            $t = [regex]::Replace($t, '(\s*)(<ProjectExtensions>)', "$eol  <ItemGroup>$eol    $($entry.TrimEnd())$eol  </ItemGroup>`$1`$2", 1)
        }
        $changed = $true
    }
    if ($changed) { Write-TextFile $cfg.Project $t $p.Bom }
    $file
}

function Remove-TcLibGvl($cfg, [string]$name, [string]$ext = 'TcGVL') {
    $file = Join-Path (Get-GvlFolder $cfg) "$name.$ext"
    if (Test-Path $file) { Remove-Item $file }
    $p = Read-TextFile $cfg.Project
    $t = [regex]::Replace($p.Text, "\s*<Compile Include=`"TcLib\\$name\.$ext`">\s*<SubType>Code</SubType>\s*</Compile>", '')
    if ($t -ne $p.Text) { Write-TextFile $cfg.Project $t $p.Bom }
}

# TcLibVersion: this library's own version as constants, so libraries that use it can check it at compile time.
function Update-VersionGvl($cfg, [string]$version) {
    $v = ConvertTo-TcVersion $version
    Write-TcLibGvl $cfg 'TcLibVersion' @"
// Generated by TcLib.psm1 (Set-TcLibVersion). Don't edit: the next version bump overwrites it.
// Libraries that use this one read NUMBER to check, when they compile, that they got a compatible version.
{attribute 'qualified_only'}
VAR_GLOBAL CONSTANT
    MAJOR : UINT := $($v.Major);
    MINOR : UINT := $($v.Minor);
    PATCH : UINT := $($v.Patch);
    NUMBER : UDINT := $($v.Number); // MAJOR * 1000000 + MINOR * 1000 + PATCH
    TEXT : STRING(23) := '$($v.Text)';
END_VAR
"@ | Out-Null
}

# TcLibRequires: a function with one variable per guarded dependency. Its subrange type only accepts
# the supported versions, so a project that resolves the dependency outside the range fails to compile
# (C0032), on a line whose name says what is needed. It is a function, not a GVL: a global initialised
# from another library's constant fails with C0268 (initialisation order) once it is always linked.
function Update-GuardGvl($cfg) {
    $deps = Get-ConfigValue $cfg.Raw 'dependencies'
    $lines = @()
    if ($deps) {
        foreach ($p in $deps.PSObject.Properties) {
            $d = $p.Value
            if (-not (Get-ConfigValue $d 'guard' $false)) { continue }
            $min = ConvertTo-TcVersion $d.min
            $max = ConvertTo-TcVersion $d.below
            $ns = $d.namespace
            $id = ($p.Name -replace '[^A-Za-z0-9]', '_')
            $label = "${id}_from_$($min.Text -replace '\.', '_')_below_$($max.Text -replace '\.', '_')"
            $lines += "    $label : UDINT($($min.Number)..$($max.Number - 1)) := $ns.TcLibVersion.NUMBER;"
        }
    }
    Remove-TcLibGvl $cfg 'TcLibRequires' 'TcGVL'   # earlier versions of this tool wrote a GVL
    if (-not $lines) { Remove-TcLibGvl $cfg 'TcLibRequires' 'TcPOU'; return }
    Write-TcLibGvl $cfg 'TcLibRequires' @"
// Generated by TcLib.psm1 (Set-TcLibDependency). Don't edit: it is rewritten from tclib.json.
// A compile error on one of these lines (C0032 "Cannot convert type") means the project resolved that
// library to a version this library doesn't support. The name says which versions it needs:
// <library>_from_<min>_below_<max>. Fix it in the project's placeholder resolution (References > Placeholders).
// 'linkalways' matters: without it a project compiles only the library objects it uses, and skips this check.
{attribute 'linkalways'}
FUNCTION TcLibRequires : BOOL
VAR
$($lines -join "`r`n")
END_VAR
"@ -Implementation 'TcLibRequires := TRUE;' | Out-Null
}

#endregion

#region changing the project

function Set-TcLibVersion {
    <#
    .SYNOPSIS
    Bumps the library version in the .plcproj (and the TcLibVersion constants, if enabled).
    .EXAMPLE
    Set-TcLibVersion -Bump minor
    #>
    [CmdletBinding(DefaultParameterSetName = 'Bump')]
    param(
        [Parameter(ParameterSetName = 'Bump', Mandatory, Position = 0)][ValidateSet('major', 'minor', 'patch')][string]$Bump,
        [Parameter(ParameterSetName = 'Set', Mandatory)][string]$Version,
        [string]$Config)
    $cfg = Read-TcLibConfig $Config
    $p = Read-TextFile $cfg.Project
    $old = Get-TagValue $p.Text 'ProjectVersion'
    if ($Bump) {
        $v = ConvertTo-TcVersion $old
        $Version = switch ($Bump) {
            'major' { "$($v.Major + 1).0.0" }
            'minor' { "$($v.Major).$($v.Minor + 1).0" }
            'patch' { "$($v.Major).$($v.Minor).$($v.Patch + 1)" }
        }
    }
    [void](ConvertTo-TcVersion $Version)
    $t = $p.Text -replace '<ProjectVersion>[^<]*</ProjectVersion>', "<ProjectVersion>$Version</ProjectVersion>"
    Write-TextFile $cfg.Project $t $p.Bom
    if (Get-ConfigValue $cfg.Raw 'versionConstants' $true) { Update-VersionGvl $cfg $Version }
    "$((Get-TagValue $t 'Title')): $old -> $Version"
}

function Set-TcLibDependency {
    <#
    .SYNOPSIS
    Makes this library use another library through a placeholder: by default the given version, and in
    a project any compatible version (from -Version up to the next breaking version, or -Below).
    .DESCRIPTION
    Converts a fixed library reference into a placeholder, or updates an existing placeholder. Records
    the package id and version range in tclib.json (used for the package's dependencies) and, unless
    -NoGuard, a compile-time check that the version a project resolves is in the range. The guard needs
    the other library to have TcLibVersion constants (released with this tool).
    .EXAMPLE
    Set-TcLibDependency mobject-core 0.10.3 -PackageId Mobject.TwinCAT.Lib.Core
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Name,
        [Parameter(Mandatory, Position = 1)][string]$Version,
        [string]$Below,
        [string]$PackageId,
        [string]$Company,
        [switch]$NoGuard,
        [string]$Config)
    $cfg = Read-TcLibConfig $Config
    [void](ConvertTo-TcVersion $Version)
    if (-not $Below) { $Below = Get-NextBreakingVersion $Version }
    if ((ConvertTo-TcVersion $Below).Number -le (ConvertTo-TcVersion $Version).Number) { throw "-Below $Below must be higher than $Version" }

    $p = Read-TextFile $cfg.Project
    $t = $p.Text; $eol = Get-Eol $t
    $esc = [regex]::Escape($Name)
    $fixed = [regex]::Match($t, "<LibraryReference Include=`"$esc,([^,`"]+),([^`"]+)`">\s*<Namespace>([^<]*)</Namespace>\s*</LibraryReference>")
    $ph = [regex]::Match($t, "<PlaceholderReference Include=`"$esc`">\s*<DefaultResolution>([^,<]+), ([^ <]+) \(([^)<]*)\)</DefaultResolution>\s*<Namespace>([^<]*)</Namespace>")
    if ($ph.Success) {
        $Company = $ph.Groups[3].Value; $ns = $ph.Groups[4].Value
        $t = $t.Substring(0, $ph.Index) + "<PlaceholderReference Include=`"$Name`">$eol      <DefaultResolution>$Name, $Version ($Company)</DefaultResolution>$eol      <Namespace>$ns</Namespace>" + $t.Substring($ph.Index + $ph.Length)
    } elseif ($fixed.Success) {
        $Company = $fixed.Groups[2].Value; $ns = $fixed.Groups[3].Value
        $t = $t.Substring(0, $fixed.Index) + "<PlaceholderReference Include=`"$Name`">$eol      <DefaultResolution>$Name, $Version ($Company)</DefaultResolution>$eol      <Namespace>$ns</Namespace>$eol    </PlaceholderReference>" + $t.Substring($fixed.Index + $fixed.Length)
    } else {
        if (-not $Company) { throw "$Name isn't referenced yet. Add it in XAE, or pass -Company to add it here." }
        $ns = $Name -replace '[^A-Za-z0-9_]', '_'
        $entry = "<PlaceholderReference Include=`"$Name`">$eol      <DefaultResolution>$Name, $Version ($Company)</DefaultResolution>$eol      <Namespace>$ns</Namespace>$eol    </PlaceholderReference>$eol    "
        $t2 = [regex]::Replace($t, '(<ItemGroup>\s*)(<PlaceholderReference Include=)', "`$1$entry`$2", 1)
        if ($t2 -eq $t) { $t2 = [regex]::Replace($t, '(\s*)(<ProjectExtensions>)', "$eol  <ItemGroup>$eol    $($entry.TrimEnd())$eol  </ItemGroup>`$1`$2", 1) }
        $t = $t2
    }
    Write-TextFile $cfg.Project $t $p.Bom

    if (-not (Get-ConfigValue $cfg.Raw "dependencies")) {
        $cfg.Raw | Add-Member NoteProperty dependencies ([pscustomobject]@{}) -Force
    }
    $old = Get-ConfigValue $cfg.Raw.dependencies $Name
    if (-not $PackageId) { $PackageId = Get-ConfigValue $old 'packageId' $Name }
    $entry = [pscustomobject][ordered]@{ packageId = $PackageId; min = $Version; below = $Below; namespace = $ns; guard = (-not $NoGuard) }
    $cfg.Raw.dependencies | Add-Member NoteProperty $Name $entry -Force
    Save-TcLibConfig $cfg
    Update-GuardGvl $cfg
    "$Name -> placeholder, default $Version, accepts [$Version, $Below), package $PackageId$(if ($NoGuard) { ', no compile-time guard' })"
}

#endregion

#region building (TwinCAT Automation Interface)

$script:XaeHelpersLoaded = $false
function Initialize-Xae {
    if ($script:XaeHelpersLoaded) { return }
    if ([Threading.Thread]::CurrentThread.ApartmentState -ne 'STA') { throw 'Building needs an STA shell: run powershell.exe (not pwsh -MTA).' }
    if (-not ('TcLibMessageFilter' -as [type])) {
        Add-Type -TypeDefinition @"
using System;
using System.Runtime.InteropServices;
[ComImport, Guid("00000016-0000-0000-C000-000000000046"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
interface IOleMessageFilter {
    [PreserveSig] int HandleInComingCall(int dwCallType, IntPtr hTaskCaller, int dwTickCount, IntPtr lpInterfaceInfo);
    [PreserveSig] int RetryRejectedCall(IntPtr hTaskCallee, int dwTickCount, int dwRejectType);
    [PreserveSig] int MessagePending(IntPtr hTaskCallee, int dwTickCount, int dwPendingType);
}
// Retries calls XAE rejects while it is busy (RPC_E_CALL_REJECTED), for up to 5 minutes.
public class TcLibMessageFilter : IOleMessageFilter {
    [DllImport("Ole32.dll")] static extern int CoRegisterMessageFilter(IOleMessageFilter n, out IOleMessageFilter o);
    public static void Register() { IOleMessageFilter o; CoRegisterMessageFilter(new TcLibMessageFilter(), out o); }
    public static void Revoke() { IOleMessageFilter o; CoRegisterMessageFilter(null, out o); }
    int IOleMessageFilter.HandleInComingCall(int a, IntPtr b, int c, IntPtr d) { return 0; }
    int IOleMessageFilter.RetryRejectedCall(IntPtr h, int tick, int type) { return (type == 2 && tick < 300000) ? 200 : -1; }
    int IOleMessageFilter.MessagePending(IntPtr h, int tick, int type) { return 2; }
}
"@
    }
    $ide = 'C:\Program Files\Beckhoff\TcXaeShell\Common7\IDE\PublicAssemblies'
    $sysman = (Get-ChildItem "$env:WINDIR\Microsoft.NET\assembly\GAC_MSIL\TCatSysManagerLib" -Recurse -Filter TCatSysManagerLib.dll | Select-Object -First 1).FullName
    if (-not $sysman) { throw 'TCatSysManagerLib not found: is TwinCAT XAE installed?' }
    foreach ($a in 'Microsoft.VisualStudio.Interop.dll', 'envdte.dll', 'envdte80.dll') { [void][Reflection.Assembly]::LoadFrom("$ide\$a") }
    [void][Reflection.Assembly]::LoadFrom($sysman)
    if (-not ('TcLibXae' -as [type])) {
        Add-Type -ReferencedAssemblies "$ide\Microsoft.VisualStudio.Interop.dll", "$ide\envdte.dll", "$ide\envdte80.dll", $sysman -TypeDefinition @"
using TCatSysManagerLib;
public static class TcLibXae {
    // Typed calls PowerShell's late binding can't make.
    public static bool CheckAllObjects(object nestedProject) { return ((ITcPlcIECProject2)nestedProject).CheckAllObjects(); }
    public static string BuildOutput(object dte) {
        foreach (EnvDTE.OutputWindowPane p in ((EnvDTE80.DTE2)dte).ToolWindows.OutputWindow.OutputWindowPanes)
            if (p.Name == "Build") return p.TextDocument.StartPoint.CreateEditPoint().GetText(p.TextDocument.EndPoint);
        return "";
    }
}
"@
    }
    $script:XaeHelpersLoaded = $true
}

function Get-PlcNodeName($cfg) {
    # The PLC's node name under TIPC comes from the .tspproj/.tsproj entry (or its separate .xti file) that points at the .plcproj.
    $leaf = Split-Path $cfg.Project -Leaf
    $dir = Split-Path $cfg.Solution -Parent
    foreach ($f in Get-ChildItem $dir -Recurse -Include *.tspproj, *.tsproj, *.xti) {
        $m = [regex]::Match((Get-Content $f.FullName -Raw), "<Project [^>]*Name=`"([^`"]+)`"[^>]*PrjFilePath=`"[^`"]*$([regex]::Escape($leaf))`"")
        if ($m.Success) { return $m.Groups[1].Value }
    }
    throw "No TwinCAT project in $dir refers to $leaf"
}

function Install-TcLib {
    <#
    .SYNOPSIS
    Compiles the library in XAE (headless), saves it as <out>\<Title>_<Version>.library (or
    .compiled-library when tclib.json "format" or -Format is "compiled") and installs it in this PC's
    library repository.
    #>
    [CmdletBinding()] param([string]$Config, [switch]$Visible, [switch]$NoInstall, [ValidateSet('source', 'compiled')][string]$Format)
    $cfg = Read-TcLibConfig $Config
    $fmt = if ($Format) { $Format.ToLowerInvariant() } else { $cfg.Format }
    $ext = if ($fmt -eq 'compiled') { 'compiled-library' } else { 'library' }
    $lib = Get-TcLib -Config $cfg.Path
    $node = Get-PlcNodeName $cfg
    Initialize-Xae
    if (-not (Test-Path $cfg.Output)) { [void](New-Item -ItemType Directory $cfg.Output) }
    $out = Join-Path $cfg.Output "$($lib.Title)_$($lib.Version).$ext"
    $tmpDir = Join-Path $env:TEMP ('tclib-' + [guid]::NewGuid().ToString('N'))
    [void](New-Item -ItemType Directory $tmpDir)
    $tmp = Join-Path $tmpDir (Split-Path $out -Leaf)   # SaveAsLibrary won't overwrite, so save to a fresh folder

    Write-Host "Building $($lib.Title) $($lib.Version) ($fmt) in XAE (this takes a while; large libraries take minutes)"
    # XAE rewrites the solution's project files and .sln when it closes (ProgramVersion, option blobs, VS version): noise in git.
    # Put them back afterwards.
    $keep = @{}
    $slnDir = Split-Path $cfg.Solution -Parent
    $others = Get-ChildItem $slnDir -Recurse -File -Include *.plcproj, *.tsproj, *.tspproj, *.xti | ForEach-Object { $_.FullName }
    foreach ($f in @($cfg.Project, $cfg.Solution) + @($others) | Select-Object -Unique) { $keep[$f] = [IO.File]::ReadAllBytes($f) }
    [TcLibMessageFilter]::Register()
    $dte = $null
    try {
        $dte = New-Object -ComObject 'TcXaeShell.DTE.17.0'
        $dte.SuppressUI = -not $Visible
        $dte.MainWindow.Visible = [bool]$Visible
        $dte.UserControl = $false
        try { $dte.GetObject('TcAutomationSettings').SilentMode = -not $Visible } catch { }
        $dte.Solution.Open($cfg.Solution)
        Start-Sleep 5
        $sm = $null
        for ($i = 1; $i -le $dte.Solution.Projects.Count; $i++) {
            $o = $dte.Solution.Projects.Item($i).Object
            try { if ($o.LookupTreeItem("TIPC^$node")) { $sm = $o; break } } catch { }
        }
        if (-not $sm) { throw "TIPC^$node not found in $($cfg.Solution)" }
        $iec = $sm.LookupTreeItem("TIPC^$node^$node Project")
        $ok = [TcLibXae]::CheckAllObjects($iec)
        $log = [TcLibXae]::BuildOutput($dte)
        ($log -split "`n") | Where-Object { $_ -match 'error|warning|complete' } | Select-Object -Last 40 | ForEach-Object { Write-Host $_.TrimEnd() }
        if (-not $ok) { throw "$($lib.Title) $($lib.Version) has compile errors (see above)" }
        $iec.SaveAsLibrary($tmp, $false)
        Copy-Item $tmp $out -Force
        if (-not $NoInstall) {
            $refs = $sm.LookupTreeItem("TIPC^$node^$node Project^References")
            $refs.InstallLibrary('System', $out, $true)
        }
    } finally {
        if ($dte) { try { $dte.Quit() } catch { } }
        [TcLibMessageFilter]::Revoke()
        Remove-Item $tmpDir -Recurse -Force -ErrorAction SilentlyContinue
    }
    for ($i = 0; $i -lt 60 -and (Get-Process TcXaeShell -ErrorAction SilentlyContinue); $i++) { Start-Sleep 1 }
    foreach ($f in $keep.Keys) { [IO.File]::WriteAllBytes($f, $keep[$f]) }
    if (-not $NoInstall) { Assert-InstalledLibrary (Get-InstalledLibraryFolder $lib) $fmt }
    Get-Item $out
}

# Stops a release that would leak source or ship a library XAE can't read.
function Assert-InstalledLibrary([string]$folder, [string]$format) {
    $files = @(Get-ChildItem $folder -File)
    $source = @($files | Where-Object { $_.Name -like '*.library' })
    $compiled = @($files | Where-Object { $_.Name -like '*.compiled-library*' })
    if ($format -eq 'compiled' -and ($source.Count -or $compiled.Count -ne 1)) {
        throw "$folder should hold only a compiled library but has: $(($source + $compiled).Name -join ', '). Remove this version from the library repository and run Install-TcLib again."
    }
    if ($format -eq 'source' -and ($compiled.Count -or $source.Count -ne 1)) {
        throw "$folder should hold only a source library but has: $(($source + $compiled).Name -join ', '). Remove this version from the library repository and run Install-TcLib again."
    }
    # XAE installs a library it can't load without any message; its index is then about 90 bytes (909 for a one-block library).
    $index = Join-Path $folder 'browsercache'
    if (-not (Test-Path $index) -or (Get-Item $index).Length -lt 200) {
        throw "XAE installed the library but it loads empty (every type would be unknown). In a compiled library an enum declared inline, like 'state : (IDLE, BUSY);', causes this: give it a name in its own DUT."
    }
}

#endregion

#region packaging

function Get-InstalledLibraryFolder($lib) {
    $base = Join-Path $env:ALLUSERSPROFILE "Beckhoff\TwinCAT\PlcEngineering\Managed Libraries\$($lib.Company)\$($lib.Title)"
    foreach ($v in $lib.Version, "$($lib.Version).0") {
        $d = Join-Path $base $v
        if (Test-Path (Join-Path $d 'projectinfo')) { return $d }
    }
    throw "$($lib.Title) $($lib.Version) ($($lib.Company)) isn't installed in XAE on this PC (looked in $base). Run Install-TcLib."
}

function Invoke-TcPkg([string[]]$TcArgs) {
    $ErrorActionPreference = 'Continue'   # tcpkg writes progress to stderr
    $out = & tcpkg @TcArgs 2>&1 | ForEach-Object { "$_" }
    $code = $LASTEXITCODE
    $out | Where-Object { $_ -and $_ -notmatch '^\s*$|^System\.Management\.Automation\.RemoteException$|^TcPkg \d' } | ForEach-Object { Write-Host "  $_" }
    if ($code -ne 0) { throw "tcpkg $($TcArgs[0]) failed (exit $code)" }
}

function Get-Secret([string]$envName, [string]$prompt) {
    if ($envName) {
        $v = [Environment]::GetEnvironmentVariable($envName)
        if ($v) { return $v }
    }
    $s = Read-Host -AsSecureString $prompt
    [Runtime.InteropServices.Marshal]::PtrToStringBSTR([Runtime.InteropServices.Marshal]::SecureStringToBSTR($s))
}

function Invoke-TcLibSign($cfg, [string]$nupkg) {
    $s = Get-ConfigValue $cfg.Raw 'signing'
    if (-not $s) { throw 'tclib.json has no "signing" section: TcPkg refuses unsigned packages.' }
    $ts = Get-ConfigValue $s 'timestampServer' 'http://timestamp.digicert.com'
    $thumb = Get-ConfigValue $s 'thumbprint'
    $pfx = Get-ConfigValue $s 'pfx'
    if ($thumb) {
        Invoke-TcPkg @('sign', $nupkg, '--thumbprint', $thumb, '--timestamp-server', $ts)
    } elseif ($pfx) {
        if (-not [IO.Path]::IsPathRooted($pfx)) { $pfx = Join-Path $cfg.Root $pfx }
        $pw = Get-Secret (Get-ConfigValue $s 'passwordEnv') "Password for $(Split-Path $pfx -Leaf)"
        Invoke-TcPkg @('sign', $nupkg, '--pfx', $pfx, '-p', $pw, '--timestamp-server', $ts)
    } else { throw 'signing needs "thumbprint" or "pfx"' }
}

function Invoke-TcLibPush($cfg, [string]$nupkg) {
    $f = Get-ConfigValue $cfg.Raw 'feed'
    if (-not $f) { throw 'tclib.json has no "feed" section' }
    $src = Get-ConfigValue $f 'source'
    if ($src -and -not ($src -match '^https?://') -and -not [IO.Path]::IsPathRooted($src)) { $src = Join-Path $cfg.Root $src }
    if ($src -and (Test-Path $src -PathType Container)) {
        $dest = Join-Path $src (Split-Path $nupkg -Leaf)
        if (Test-Path $dest) { throw "$dest already exists: a released version is never replaced. Bump the version." }
        Copy-Item $nupkg $src
        Write-Host "  copied to $src"
        return
    }
    $a = @('push', $nupkg)
    if ($src) { $a += '-s', $src } else { $a += '-n', (Get-ConfigValue $f 'name') }
    $keyEnv = Get-ConfigValue $f 'apiKeyEnv'
    if ($keyEnv) { $a += '-k', (Get-Secret $keyEnv "API key for the feed") }
    Invoke-TcPkg $a
}

function Set-NuspecVersionAndDependencies([string]$nuspec, [string]$version, $deps) {
    [xml]$x = Get-Content $nuspec -Raw
    $ns = $x.DocumentElement.NamespaceURI
    $meta = $x.package.metadata
    $meta.version = $version
    $depNode = $meta.SelectSingleNode('*[local-name()="dependencies"]')
    if (-not $depNode) { $depNode = $meta.AppendChild($x.CreateElement('dependencies', $ns)) }
    foreach ($d in $deps) {
        foreach ($old in @($depNode.SelectNodes("*[local-name()='dependency'][@id='$($d.Id)']"))) { [void]$depNode.RemoveChild($old) }
        $e = $x.CreateElement('dependency', $ns)
        $e.SetAttribute('id', $d.Id); $e.SetAttribute('version', $d.Range)
        [void]$depNode.AppendChild($e)
    }
    $x.Save($nuspec)
}

function Publish-TcLib {
    <#
    .SYNOPSIS
    Releases the library: build and install it (unless -SkipBuild), collect the installed files,
    write the package version and dependency ranges, pack, sign and (with -Push) push.
    #>
    [CmdletBinding()] param([string]$Config, [switch]$Push, [switch]$SkipBuild, [switch]$Visible)
    $cfg = Read-TcLibConfig $Config
    $lib = Get-TcLib -Config $cfg.Path
    $id = $lib.PackageId
    if (-not $id) { throw 'tclib.json needs "packageId"' }
    $nupkg = Join-Path $cfg.Output "$id.$($lib.Version).nupkg"
    if (Test-Path $nupkg) { throw "$nupkg already exists. Bump the version (Set-TcLibVersion), or delete it to rebuild an unreleased version." }

    # Every placeholder to a library listed in tclib.json "dependencies" becomes a package dependency.
    $deps = @()
    foreach ($r in $lib.References) {
        $d = Get-ConfigValue (Get-ConfigValue $cfg.Raw 'dependencies') $r.Library
        if (-not $d) { continue }
        if ($r.Kind -eq 'fixed') { throw "$($r.Library) is a fixed reference. Run Set-TcLibDependency $($r.Library) <version> first." }
        if ($r.Version -ne $d.min) { throw "$($r.Library): the placeholder default is $($r.Version) but tclib.json says min $($d.min). Run Set-TcLibDependency again." }
        $deps += [pscustomobject]@{ Id = $d.packageId; Range = "[$($d.min), $($d.below))" }
    }

    if (-not $SkipBuild) { [void](Install-TcLib -Config $cfg.Path -Visible:$Visible) }
    $installed = Get-InstalledLibraryFolder $lib
    Assert-InstalledLibrary $installed $cfg.Format

    $stage = Join-Path $cfg.Output "stage\$id"
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    $src = Split-Path $cfg.Nuspec -Parent
    [void](New-Item -ItemType Directory $stage)
    Get-ChildItem $src -Force | Where-Object { $_.Name -ne 'library' } | Copy-Item -Destination $stage -Recurse
    [void](New-Item -ItemType Directory (Join-Path $stage 'library'))
    Copy-Item (Join-Path $installed '*') (Join-Path $stage 'library')
    $info = "`$LibraryVendor = '$($lib.Company -replace "'", "''")'`r`n`$LibraryName = '$($lib.Title -replace "'", "''")'`r`n`$LibraryVersion = '$($lib.Version)'`r`n"
    [IO.File]::WriteAllText((Join-Path $stage 'tools\libraryinfo.ps1'), $info, [Text.Encoding]::ASCII)
    $stagedNuspec = Join-Path $stage (Split-Path $cfg.Nuspec -Leaf)
    Set-NuspecVersionAndDependencies $stagedNuspec $lib.Version $deps

    Write-Host "Packing $id $($lib.Version)"
    foreach ($d in $deps) { Write-Host "  depends on $($d.Id) $($d.Range)" }
    Invoke-TcPkg @('pack', $stagedNuspec, '-o', $cfg.Output)
    Write-Host 'Signing'
    Invoke-TcLibSign $cfg $nupkg
    if ($Push) { Write-Host 'Pushing'; Invoke-TcLibPush $cfg $nupkg }
    Get-Item $nupkg
}

function New-TcReleaseSet {
    <#
    .SYNOPSIS
    Packs a release set: a package with no files that pins exact versions of other packages.
    .EXAMPLE
    New-TcReleaseSet MyLibrariesRelease 2026.12.0 @{ 'MyCustomLibraryPackage' = '1.2.3' } -Push
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory, Position = 0)][string]$Id,
        [Parameter(Mandatory, Position = 1)][string]$Version,
        [Parameter(Mandatory, Position = 2)][hashtable]$Packages,
        [string]$Description = 'Pins a tested set of library package versions.',
        [string]$Authors,
        # InstallationLevel1: without it TcPkg asks for admin rights (seen in a dry run), as for any package.
        [string]$Tags = 'InstallationLevel1',
        [switch]$Push,
        [string]$Config)
    $cfg = Read-TcLibConfig $Config
    if (-not $Authors) { $Authors = (Get-TcLib -Config $cfg.Path).Company }
    $nupkg = Join-Path $cfg.Output "$Id.$Version.nupkg"
    if (Test-Path $nupkg) { throw "$nupkg already exists" }
    $stage = Join-Path $cfg.Output "stage\$Id"
    if (Test-Path $stage) { Remove-Item $stage -Recurse -Force }
    [void](New-Item -ItemType Directory $stage -Force)
    $depXml = ($Packages.GetEnumerator() | Sort-Object Name | ForEach-Object { "      <dependency id=`"$($_.Name)`" version=`"[$($_.Value)]`" />" }) -join "`r`n"
    $nuspec = Join-Path $stage "$Id.nuspec"
    $esc = { param($s) [Security.SecurityElement]::Escape($s) }
    [IO.File]::WriteAllText($nuspec, @"
<?xml version="1.0" encoding="utf-8"?>
<package xmlns="http://schemas.microsoft.com/packaging/2015/06/nuspec.xsd">
  <metadata>
    <id>$(& $esc $Id)</id>
    <version>$(& $esc $Version)</version>
    <authors>$(& $esc $Authors)</authors>
    <description>$(& $esc $Description)</description>
    <tags>$(& $esc $Tags)</tags>
    <dependencies>
$depXml
    </dependencies>
  </metadata>
  <files />
</package>
"@, (New-Object Text.UTF8Encoding($false)))
    Invoke-TcPkg @('pack', $nuspec, '-o', $cfg.Output)
    Invoke-TcLibSign $cfg $nupkg
    if ($Push) { Invoke-TcLibPush $cfg $nupkg }
    Get-Item $nupkg
}

#endregion

Export-ModuleMember -Function Get-TcLib, Set-TcLibVersion, Set-TcLibDependency, Install-TcLib, Publish-TcLib, New-TcReleaseSet
