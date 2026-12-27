---
name: tcpkg-library-package
description: Package a TwinCAT 3 PLC library (.library) as a signed TcPkg package, serve it from a feed, install it, release new versions (scripts/TcLib.psm1 release tool), manage version ranges between libraries and pin a tested set of versions. Use when asked to make, update, sign, publish or install a TcPkg/NuGet package for a TwinCAT library, to set up package signing certificates, or to pin library versions across PCs.
---

# Package a TwinCAT library with TcPkg

This file is the step-by-step version of the repo's [README](../../../README.md), written so a
person can follow it and an AI agent can run it. The README explains *why*; this file is the
*what to do*. Tested with TwinCAT 3.1.4026.28 and TcPkg 2.6.24.

## Before you start: what you need

Ask for (or find) these before doing anything:

| Input | Example | Where it comes from |
|---|---|---|
| Library Company | `My Company` | library project properties in XAE |
| Library Title | `My Custom Library` | library project properties |
| Library Version | `1.2.3` | library project properties |
| Package id | `MyCompany.TwinCAT.Lib.MyCustomLibrary` | your choice; one id per library, never renamed |
| Feed | `C:\LocalFeed` or a NuGet server URL | your choice |
| Signing certificate | `signing.pfx` + password, or a thumbprint | see [Signing](#4-sign) |

Company, Title and Version must match the library exactly: they name the install folder
`C:\ProgramData\Beckhoff\TwinCAT\PlcEngineering\Managed Libraries\<Company>\<Title>\<Version>\`.

## Who does what

- **Needs an elevated (admin) shell:** `tcpkg certificate add` (once per PC), importing the root into
  `Cert:\LocalMachine\Root` on the signing PC, and installing a package that lacks the
  `InstallationLevel1` tag. An agent without admin rights should prepare the command and ask the
  person to run it.
- **No admin needed (tested):** `tcpkg source add`, `push`, and `install`/`uninstall` of packages tagged
  `InstallationLevel1`, once the root is trusted.
- **Needs a person:** typing passwords for the `.pfx` or feed, and deciding where the root key lives.
  Never write a password or private key into the repo, a log or a chat.
- **Never do:** `tcpkg config unset -n verifySignatures`. It switches signature checks off for every
  feed, Beckhoff's included. Sign the package instead.

## Fast path: the release tool

If the library's repo has a `tclib.json` (settings: README "Releasing with the release tool"), use
`scripts/TcLib.psm1` instead of steps 1–4 below. Windows PowerShell 5.1, on a PC with XAE.

```powershell
Import-Module .\scripts\TcLib.psm1
Get-TcLib                                  # check: title, version, references
Set-TcLibVersion -Bump patch               # patch = fix, minor = new features, major (minor for 0.x) = breaking
Publish-TcLib -Push                        # build in XAE, install, collect, pack, sign, push
```

- Every change to a library gets a new version: never republish a version (the tool refuses).
- A library that uses another of your libraries: `Set-TcLibDependency <Library> <min version> -PackageId <its package id>`
  once, and again when it needs a newer minimum. It turns the reference into a placeholder whose
  default is that version, sets the package range `[min, next breaking)` (or `-Below <version>`), and
  writes a compile-time guard (`TcLib\TcLibRequires`). Use `-NoGuard` only if the other library was
  released without this tool (it then has no `TcLib\TcLibVersion` constants).
- Release in dependency order: the library others use first. A dependant only needs a new release
  when it needs a newer minimum, or the dependency made a breaking change.
- Pin a tested set: `New-TcReleaseSet <Id> <Version> @{ '<package id>' = '<version>'; ... } -Push`.
- To keep the code closed, set `"format": "compiled"` in `tclib.json`. The library must not declare an
  enum inline (`state : (IDLE, BUSY);`): give each one its own DUT. XAE 4026.28 saves and installs
  such a compiled library without an error, but it loads empty. The tool checks for this, and refuses
  to pack source files in a compiled package.
- Commit the version bump, `tclib.json` and the generated `TcLib` folder with the code.
- Check after `Publish-TcLib`: "Compile complete -- 0 errors", "depends on <id> [min, below)" for each
  dependency, "Package signed successfully".

## Steps (by hand)

### 1. Install the library in XAE once

On the engineering PC, install the `.library` with the Library Repository's **Install** button (or,
from the Automation Interface, `References.InstallLibrary('System', '<file>.library', $true)`).

Check: the folder `Managed Libraries\<Company>\<Title>\<Version>\` exists and holds four files: the
`.library` (or `.compiled-library-ge33`), `browsercache`, `dependencies` and `projectinfo`.

### 2. Collect it into the package

```powershell
powershell -ExecutionPolicy Bypass -File scripts\collect-library.ps1 -Vendor '<Company>' -Name '<Title>' -Version <Version>
```

Check: `src\library\` holds the four files and `src\tools\libraryinfo.ps1` has the three values.
Don't copy only the `.library`: XAE reports "Managed Library ... not found" without the other three.

### 3. Edit the nuspec and pack

In `src\MyCustomLibraryPackage.nuspec` (copy and rename it for a real library):

- set `<id>` and `<version>` (= the library version; one package per library version);
- keep `AllowMultipleVersions` in `<tags>` (without it a new version "upgrades" the old one and
  leaves its files behind, untracked);
- list library packages this library needs in `<dependencies>`;
- replace `src\tools\LICENSE.txt` with the real licence.

```powershell
tcpkg pack "src\<Package>.nuspec" -o "<Feed folder>"
```

Check: the output says it created `<id>.<version>.nupkg`.

### 4. Sign

Every package must be signed: TcPkg refuses unsigned packages (`Failure_MissingP7S`).

**First time only: create the certificates.** Use the OpenSSL recipe in the README section
"Recommended: your own root plus a signing certificate" (config in `scripts/pki/ca.cnf`). It gives
`root.cer` (public, PCs trust it), `root.key` (keep offline), `signing.pfx` (the signing key) and
`root.crl`. On the signing PC, as admin, import `root.cer` into `Cert:\LocalMachine\Root` and copy
`root.crl` to the path in `CRL_URI`; without that, `tcpkg sign` fails with "Certificate chain
validation failed". `scripts/pki/.gitignore` keeps keys out of git: don't override it.

**Every package:** always with a timestamp, or the package is refused once the certificate expires.

```powershell
tcpkg sign "<Feed folder>\<id>.<version>.nupkg" --pfx signing.pfx -p <password> --timestamp-server http://timestamp.digicert.com
tcpkg verify "<Feed folder>\<id>.<version>.nupkg"
```

Check: `tcpkg verify` reports the package integrity as valid. The signer shows as valid only on a PC
that trusts your root (step 5.1).

### 5. Install on a PC (certificate add elevated, the rest not)

```powershell
tcpkg certificate add root.cer -n "<Company> package signing"   # once per PC
tcpkg source add -n "<Feed name>" -s "<Feed folder or URL>"      # once per PC
tcpkg install <id> -n "<Feed name>"
```

For a NuGet server (tested with BaGetter): read with `tcpkg source add ... -u <user> --password-stdin`
(password on stdin) if the feed is protected; publish with `tcpkg push <nupkg> -n "<Feed name>" -k <api key>`,
or set `feed.source` to the URL and `feed.apiKeyEnv` in `tclib.json` for `Publish-TcLib -Push`. The
server refuses a wrong key and a version it already has. TcPkg caches listings: use `tcpkg list ... --no-cache`
to see a version you just pushed.

Check: `tcpkg list -i` shows the package, the Managed Libraries folder exists, and the library appears
in XAE's Library Repository.

## Releasing a new version

1. Bump the version in the library project, save and install the library in XAE (step 1).
2. Run `collect-library.ps1` with the new version (step 2).
3. Set the new `<version>` in the nuspec, pack, sign (steps 3–4).

The old version stays on the feed and stays installed beside the new one.

## Pinning a tested set

- **Packages:** a release set has only exact dependencies (`New-TcReleaseSet`, or by hand like
  `examples/release-set/MyLibrariesRelease.nuspec`, `version="[1.2.3]"`). Give it the
  `InstallationLevel1` tag (the tool does). `tcpkg install <ReleaseSetId>=<version>` installs exactly
  that set. A pinned dependency can downgrade a package that lacks `AllowMultipleVersions`.
- **PLC projects:** installing pins nothing for a reference to `*` (newest). Resolve each placeholder
  to an exact version and commit the project.
- **Libraries that use libraries:** placeholders, never fixed references (a fixed reference to A 1.0.0
  plus a project that pins A 1.0.1 links two copies of A). `Set-TcLibDependency` does this.
- TcPkg installs the **lowest** version in a dependency range, which matches the placeholder default.
  But if a newer in-range version is already installed (e.g. from a release set), TcPkg treats the
  dependency as met and the default is missing: the project must resolve the placeholder to the
  installed version, or install the default too (`tcpkg install <dep id>=<default>`).

## Troubleshooting

| Symptom | Cause | Fix |
|---|---|---|
| `Failure_MissingP7S` | package not signed | step 4 |
| `Failure_NoSignerCertificatePathValidates` | the PC doesn't trust your root, or the certificate expired and the signature has no timestamp | `tcpkg certificate add root.cer`; re-sign with `--timestamp-server` |
| `tcpkg sign`: "Certificate chain validation failed" | signing PC can't check revocation: root not in `LocalMachine\Root` or `root.crl` missing | step 4, first time only |
| Trusting only the signing certificate doesn't help | TcPkg needs the root that issued it | trust `root.cer` |
| XAE: "Managed Library ... not found" | only the `.library` was installed | collect all four files (step 2) |
| Library not listed in XAE after install | XAE's library cache | the scripts delete `Managed Libraries\cache*`; restart XAE |
| Install, uninstall or certificate add denied | not elevated | run as admin |
| Old version's files left after installing a new one | `AllowMultipleVersions` missing | add the tag, republish |
| `[<lib>, x.y.z]TcLibRequires(n) : error: C0032: Cannot convert type '<Dep>.TcLibVersion.NUMBER' to type 'UDINT (a..b)'` | the project resolves `<Dep>` outside the range `<lib>` accepts (a..b = MAJOR*1000000+MINOR*1000+PATCH) | resolve `<Dep>` to a version in range in the project's placeholders; or release `<lib>` with a new `Set-TcLibDependency` if it really works with that version |
| `TcLibRequires: C0046 ... TcLibVersion` not defined | the dependency has no version constants (not released with the tool) | `Set-TcLibDependency ... -NoGuard`, or release the dependency with the tool first |
| `Publish-TcLib`: "already exists" | that version was released already | `Set-TcLibVersion -Bump ...` |
| "Administrator privileges are required to install <package>" | the package lacks the `InstallationLevel1` tag | add the tag (the example nuspec and `New-TcReleaseSet` have it) |
| `[<lib>, x.y.z]...: C0046: Identifier '<Dep>' not defined` after a TcPkg install | a newer `<Dep>` was installed first, so `<lib>`'s placeholder default wasn't installed | resolve `<Dep>` to the installed version in the project, or `tcpkg install <dep id>=<default>` |
| `push`: "Unauthorized. Please provide a valid API key." | wrong or missing key | check `-k` / `feed.apiKeyEnv` |
| `push`: "Package already exists in the package source." | version already on the feed | bump the version |

## Not verified

Whether TcPkg honours certificate revocation, HTTPS in front of a feed, and NuGet servers other than
BaGetter (e.g. GitHub Packages). Don't promise these work; test them first.
