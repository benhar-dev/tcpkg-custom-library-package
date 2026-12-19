---
name: tcpkg-library-package
description: Package a TwinCAT 3 PLC library (.library) as a signed TcPkg package, serve it from a feed, install it, release new versions and pin a tested set of versions. Use when asked to make, update, sign, publish or install a TcPkg/NuGet package for a TwinCAT library, to set up package signing certificates, or to pin library versions across PCs.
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

- **Needs an elevated (admin) shell:** `tcpkg install`, `tcpkg uninstall`, `tcpkg certificate add`,
  and importing the root into `Cert:\LocalMachine\Root` on the signing PC. An agent without admin
  rights should prepare the command and ask the person to run it.
- **Needs a person:** typing passwords for the `.pfx` or feed, and deciding where the root key lives.
  Never write a password or private key into the repo, a log or a chat.
- **Never do:** `tcpkg config unset -n verifySignatures`. It switches signature checks off for every
  feed, Beckhoff's included. Sign the package instead.

## Steps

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

### 5. Install on a PC (elevated shell)

```powershell
tcpkg certificate add root.cer -n "<Company> package signing"   # once per PC
tcpkg source add -n "<Feed name>" -s "<Feed folder or URL>"      # once per PC
tcpkg install <id> -n "<Feed name>"
```

For a NuGet server with credentials: `tcpkg source add ... -u <user> --password-stdin` or `-k <api key>`.

Check: `tcpkg list -i` shows the package, the Managed Libraries folder exists, and the library appears
in XAE's Library Repository.

## Releasing a new version

1. Bump the version in the library project, save and install the library in XAE (step 1).
2. Run `collect-library.ps1` with the new version (step 2).
3. Set the new `<version>` in the nuspec, pack, sign (steps 3–4).

The old version stays on the feed and stays installed beside the new one.

## Pinning a tested set

- **Packages:** make a release-set package with only exact dependencies, like
  `examples/release-set/MyLibrariesRelease.nuspec` (`version="[1.2.3]"`). Pack and sign it like any
  package; `tcpkg install <ReleaseSetId>=<version>` installs exactly that set. A pinned dependency can
  downgrade a package that lacks `AllowMultipleVersions`.
- **PLC projects:** installing pins nothing for a reference to `*` (newest). Reference exact versions,
  or set a placeholder resolution.
- **Libraries that use libraries:** a fixed reference from library B to A 1.0.0 plus a project that pins
  A 1.0.1 links two copies of A. Prefer placeholder references inside your libraries, so the project's
  placeholder resolution chooses one A for the whole tree.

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

## Not verified

Whether `InstallationLevel1` lets a non-admin install, whether TcPkg honours certificate revocation, and
hosted feeds such as GitHub Packages. Don't promise these work; test them first.
