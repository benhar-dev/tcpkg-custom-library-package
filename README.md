# TcPkg Example - Create a library package

## Disclaimer

This is a personal guide not a peer reviewed journal or a sponsored publication. We make
no representations as to accuracy, completeness, correctness, suitability, or validity of any
information and will not be liable for any errors, omissions, or delays in this information or any
losses injuries, or damages arising from its display or use. All information is provided on an as
is basis. It is the reader’s responsibility to verify their own facts.

The views and opinions expressed in this guide are those of the authors and do not
necessarily reflect the official policy or position of any other agency, organization, employer or
company. Assumptions made in the analysis are not reflective of the position of any entity
other than the author(s) and, since we are critically thinking human beings, these views are
always subject to change, revision, and rethinking at any time. Please do not hold us to them
in perpetuity.

## Description

This repository shows how to deliver your own TwinCAT PLC library as a TcPkg package: build it,
sign it, serve it from your own feed, install it, and pin a tested set of library versions.

Everything here was tested with TwinCAT 3.1.4026.28 and TcPkg 2.6.24 (see [What was tested](#what-was-tested)).

> **Changes from the first version of this guide**
> - The package no longer runs RepTool. It copies the library folder into Managed Libraries, the
>   way Beckhoff's own library packages do. RepTool failed (exit 255) on some libraries in testing,
>   and the old scripts didn't check its result.
> - Signature verification stays on. You sign your packages and trust your own certificate once
>   per PC, instead of switching verification off for every feed.
> - The library's name, version and company live in one generated file (`tools\libraryinfo.ps1`)
>   instead of being typed into the uninstall script.

**Short on time, or using an AI agent?** [`.claude/skills/tcpkg-library-package/SKILL.md`](.claude/skills/tcpkg-library-package/SKILL.md)
is the same process as a checklist: inputs, commands, checks and a troubleshooting table. It is
written as an Agent Skill (a `SKILL.md` with a name and description at the top), so Claude Code picks it up automatically when this repo is open, and other agents can be pointed at it.

## How a library package works

Beckhoff's own library packages (e.g. `TwinCAT.XAE.PLC.Lib.Tc2_Math`) are NuGet packages with
Chocolatey-style PowerShell scripts in `tools\`. The install just puts four files in

```
C:\ProgramData\Beckhoff\TwinCAT\PlcEngineering\Managed Libraries\<Company>\<Title>\<Version>\
```

and deletes XAE's library cache (`Managed Libraries\cache*`) so XAE rescans.

| File | What it is |
|---|---|
| `<name>.library` (or `<name>.compiled-library-ge33`) | your library file, unchanged |
| `browsercache`, `dependencies`, `projectinfo` | written by XAE when it installs the library |

XAE needs all four. With only the `.library` file in the folder, XAE says the library is not found.
So the package ships the folder XAE produced, and the install script copies it into place.

## Creating the package

The finished example is in `./src`. `./twincat-library-src` holds the PLC project the example
library was built from; it isn't part of the package.

### 1. Install your library in XAE once

Save your library (`.library`) and install it on your engineering PC in XAE, with the Library
Repository's **Install** button. XAE creates `Managed Libraries\<Company>\<Title>\<Version>`.
Company, Title and Version come from your library's project properties:

![image](./docs/images/library-sections.png)

### 2. Collect the installed library into the package

```powershell
powershell -ExecutionPolicy Bypass -File scripts\collect-library.ps1 -Vendor 'My Company' -Name 'My Custom Library' -Version 1.2.3
```

This copies the four files into `src\library\` and writes `src\tools\libraryinfo.ps1`. The install
and uninstall scripts read the library details from that file, so they need no editing.

### 3. Edit the `.nuspec`

Copy and rename `src/MyCustomLibraryPackage.nuspec`, then edit it. Every field is commented. The
important parts:

- `<id>`: one package id per library, e.g. `MyCompany.TwinCAT.Lib.MyCustomLibrary`.
- `<version>`: the library's version. **One package per library version.**
- `<tags>`: keep `AllowMultipleVersions`. It lets several versions of the library be installed side
  by side, as XAE expects. Without it, TcPkg treats a new version as an upgrade, and the old version's
  uninstall script does not run. The old library stays in Managed Libraries, but TcPkg no longer
  knows about it.
- `<dependencies>`: other library packages your library needs (see [Pinning versions](#pinning-versions)).

### 4. Update LICENSE.txt

Replace `src/tools/LICENSE.txt` with your licence terms, including any third-party licences for
content in your library.

### 5. Pack

```powershell
tcpkg pack "C:\Path\To\src\MyCustomLibraryPackage.nuspec" -o "C:\LocalFeed"
```

## Signing

TcPkg verifies package signatures by default (`verifySignatures`), and you should leave it on:

- An unsigned package is always refused (`Failure_MissingP7S`), even if you trust a certificate.
- `tcpkg config unset -n verifySignatures` switches the check off for **every** package from **every**
  feed, Beckhoff's included.

So sign your packages, and have each PC trust your certificate once.

### What TcPkg trusts

- Its **own trust store** (`tcpkg certificate add|list|remove`, needs an elevated shell), plus
  Beckhoff's own root, which is built in.
- **Not** the Windows trusted roots. A package whose certificate chains to a root that Windows
  trusts is still refused (`Failure_NoSignerCertificatePathValidates`). A code-signing certificate
  bought from a public CA therefore gains you nothing here: you still need `tcpkg certificate add`.
- Trusting a **root** covers every signing certificate that root issued. Trusting a signing
  certificate on its own (one issued by a root that isn't trusted) does not work.
- A signature **with a timestamp** stays valid after the signing certificate expires. Without a
  timestamp, every package signed with it is refused from the day it expires.

### Recommended: your own root plus a signing certificate (what Beckhoff do)

Beckhoff sign with "Package Signing 2026", issued by their own "Beckhoff PSCA 2026 Root", and
timestamp every signature. Their signing certificate is replaced every year, and because PCs trust
the root, nothing changes on the PCs when it is replaced.

Create the root and a signing certificate with OpenSSL (it comes with Git for Windows), in Git Bash
from `scripts/pki`:

```bash
cd scripts/pki
mkdir -p newcerts && touch index.txt && echo 1000 > serial && echo 1000 > crlnumber
export CRL_URI="file:///C:/pki/root.crl"   # where the signing PC will find root.crl (see below)

# The root: valid 10 years. Keep root.key offline; it is only needed to issue signing certificates.
MSYS_NO_PATHCONV=1 openssl req -x509 -newkey rsa:4096 -keyout root.key -out root.pem -days 3650 \
  -subj "/CN=My Company Package Signing Root/O=My Company" -config ca.cnf -extensions root_ext
openssl x509 -in root.pem -outform DER -out root.cer

# A signing certificate: valid 2 years (default_days in ca.cnf).
MSYS_NO_PATHCONV=1 openssl req -newkey rsa:3072 -nodes -keyout signing.key -out signing.csr \
  -subj "/CN=My Company Package Signing 2027/O=My Company"
openssl ca -batch -config ca.cnf -cert root.pem -keyfile root.key -in signing.csr -out signing.pem -extensions signing_ext -notext
openssl pkcs12 -export -inkey signing.key -in signing.pem -certfile root.pem -out signing.pfx \
  -keypbe AES-256-CBC -certpbe AES-256-CBC -macalg sha256

# The root's revocation list, needed by the signing PC (see below).
openssl ca -gencrl -config ca.cnf -cert root.pem -keyfile root.key -out root.crl.pem
openssl crl -in root.crl.pem -outform DER -out root.crl
rm signing.key signing.csr
```

Keep `root.key`, `signing.pfx` and their passwords out of git. `root.cer` is public: it's what PCs trust.

**The signing PC needs your root in its Windows trusted roots.** Without it, `tcpkg sign` refuses
with "Certificate chain validation failed", because Windows can't check the signing certificate's
revocation status. Only the PC (or CI runner) that signs needs this; PCs that install don't.
In an elevated PowerShell on the signing PC:

```powershell
Import-Certificate -FilePath scripts\pki\root.cer -CertStoreLocation Cert:\LocalMachine\Root
Copy-Item scripts\pki\root.crl C:\pki\root.crl   # the path in CRL_URI
```

The revocation list is valid for 730 days (`default_crl_days`). Issue a fresh one with the root key
when you issue the next signing certificate.

### Sign

Always use a timestamp server (`--timestamp-server none` works, but those packages die with the
certificate):

```powershell
tcpkg sign "C:\LocalFeed\MyCustomLibraryPackage.1.2.3.nupkg" --pfx signing.pfx -p <password> --timestamp-server http://timestamp.digicert.com
```

`tcpkg sign` can also use a certificate from the Windows store (`--thumbprint`). `tcpkg verify <nupkg>`
checks a package against TcPkg's trust store.

### Quick alternative for testing: one self-signed certificate

```powershell
$cert = New-SelfSignedCertificate -Type CodeSigningCert -Subject 'CN=My Company Package Signing TEST' -KeyAlgorithm RSA -KeyLength 3072 -CertStoreLocation Cert:\CurrentUser\My -NotAfter (Get-Date).AddYears(2)
Export-Certificate -Cert $cert -FilePath my-signing.cer
tcpkg sign <nupkg> --thumbprint $cert.Thumbprint --timestamp-server http://timestamp.digicert.com
```

This works (PCs trust `my-signing.cer`), but replacing the certificate later means every PC has to
trust the new one.

## Serving the packages (feed)

A plain folder or file share is a feed. For outside users, any NuGet server works: TcPkg sources take
a user and password or an API key (`tcpkg source add ... -u <user> --password-stdin`, `-k <key>`), and
`tcpkg push` uploads.

## Installing the package on a PC

In an elevated shell. `tcpkg install`, `uninstall` and `certificate add` needed admin in testing.
Beckhoff's library packages carry `InstallationLevel1`, which looks like the tag for "no admin
needed", but that's unverified.

### 1. Trust your root (once per PC)

```powershell
tcpkg certificate add root.cer -n "My Company package signing"
```

### 2. Add your feed (once per PC)

```powershell
tcpkg source add -n "My Local Feed" -s "C:\LocalFeed"
```

### 3. Install

```powershell
tcpkg install MyCustomLibraryPackage -n "My Local Feed"
```

The library now appears in XAE's Library Repository and can be referenced. `tcpkg uninstall
MyCustomLibraryPackage` removes that version again.

## Releasing a new library version

1. Change the version in your library project, save and install the library in XAE.
2. Run `scripts\collect-library.ps1` with the new version.
3. Set the new `<version>` in the `.nuspec`.
4. Pack and sign.

The previous package version stays on the feed, and installing the new one leaves the old library
version installed next to it (`AllowMultipleVersions`).

## Pinning versions

**On the PC:** a release-set package pins an exact set. It has no files of its own, only exact
dependencies. See [`examples/release-set/MyLibrariesRelease.nuspec`](examples/release-set/MyLibrariesRelease.nuspec):

```xml
<dependency id="MyCustomLibraryPackage" version="[1.2.3]" />
```

`tcpkg install MyLibrariesRelease=2026.12.0` installs exactly those versions. You can also export
and import a list of installed packages (`tcpkg export`, `tcpkg import -i packages.config`).

**In the PLC project:** installing pins nothing in a project that references a library as `*`
(newest). Reference exact versions, or set a Placeholder resolution in the project.

**Libraries that use other libraries** need care:
- If library B has a fixed reference to library A 1.0.0, a project that pins A 1.0.1 links both
  versions of A. It then fails to build whenever a type from A crosses between them.
- If B references A through a placeholder (as Beckhoff's libraries do), the project's placeholder
  resolution picks one version of A for the whole tree, and B doesn't need rebuilding.

## Folder structure

```
├── README.md
├── .claude\skills\tcpkg-library-package\
│   └── SKILL.md                           # the same process as a checklist, for people and AI agents
├── scripts\
│   ├── collect-library.ps1                # copies the installed library into src\library, writes libraryinfo.ps1
│   └── pki\ca.cnf                         # OpenSSL config for your signing root
├── examples\release-set\
│   └── MyLibrariesRelease.nuspec          # meta-package pinning an exact set of library versions
├── src\                                   # everything that goes into the package
│   ├── MyCustomLibraryPackage.nuspec      # the package definition
│   ├── PackageIcon.png                    # icon shown in TcPkg UI
│   ├── library\                           # the installed-library folder (4 files), from collect-library.ps1
│   └── tools\
│       ├── libraryinfo.ps1                # Company, Title, Version (generated)
│       ├── chocolateyinstall.ps1          # copies library\ into Managed Libraries, clears XAE's cache
│       ├── chocolateyuninstall.ps1        # removes this version's folder, clears XAE's cache
│       ├── chocolateybeforemodify.ps1     # clears XAE's cache before upgrade/uninstall
│       └── LICENSE.txt
└── twincat-library-src\                   # the example PLC library project (not packaged)
```

## What was tested

With TwinCAT 3.1.4026.28 and TcPkg 2.6.24, December 2026:

- Copy install: removing a library folder and copying it back with these scripts. XAE lists it,
  references it and builds against it (0 errors). With only the `.library` file copied, XAE didn't
  find it.
- `tcpkg install` / `uninstall` of a signed library package with copy-only scripts: works. TcPkg
  reports "No files installed by this Package, because no MSI is present": its own file tracking
  only covers MSIs, so the scripts are responsible for the files.
- Signing: every case in [What TcPkg trusts](#what-tcpkg-trusts), including the expiry and
  timestamp behaviour (a certificate allowed to expire) and a root plus two signing certificates.
- `AllowMultipleVersions` side by side, the upgrade behaviour without it, and a release-set package
  with exact dependencies.

Not tested: `InstallationLevel1` without admin, revocation (whether TcPkg refuses a revoked signing
certificate), hosted feeds such as GitHub Packages.
