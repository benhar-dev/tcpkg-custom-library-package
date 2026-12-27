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
> - A release tool (`scripts/TcLib.psm1`) for libraries you release repeatedly: version bumps,
>   dependency ranges between your libraries, build, pack, sign and push in one command. See
>   [Releasing with the release tool](#releasing-with-the-release-tool).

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

A plain folder or file share is a feed. For outside users, any NuGet v3 server works. Tested with
[BaGetter](https://github.com/bagetter/BaGetter) in Docker, once open for reading and once with a user
and password:

```powershell
# reading: anonymous, or with a user (the password comes from stdin, nothing is prompted)
tcpkg source add -n "My Feed" -s https://packages.example.com/v3/index.json
"<password>" | tcpkg source add -n "My Feed" -s https://packages.example.com/v3/index.json -u <user> --password-stdin

# publishing: an API key, given per push or saved with the source (-k on source add)
tcpkg push MyCustomLibraryPackage.1.0.0.nupkg -n "My Feed" -k <api key>
```

What the test showed:

- `tcpkg source add` and `push` don't need admin.
- With a user configured, the server answers anonymous search and download with 401, and TcPkg lists
  and installs with the saved user.
- A wrong API key is refused ("Unauthorized. Please provide a valid API key."), and so is a version
  that's already on the feed ("Package already exists in the package source."), as long as the server
  doesn't allow overwrites (BaGetter's default).
- TcPkg caches feed listings: a version pushed a moment ago may not show in `tcpkg list` until you
  add `--no-cache`.

For a feed on your own domain, put the NuGet server behind HTTPS (a reverse proxy with a certificate),
give readers a user and password if the packages aren't public, and keep the API key with whoever
releases. Signing works the same on any feed: it's what tells a PC the package is yours.

## Installing the package on a PC

Trusting your root (step 1) needs an elevated shell, once per PC. After that, packages tagged
`InstallationLevel1` (the example `.nuspec` is) install and uninstall **without admin**: tested with
`tcpkg install`/`uninstall` from a folder feed and from both hosted feeds. Without the tag, TcPkg says
"Administrator privileges are required". A release set needs the tag too (`New-TcReleaseSet -Tags
InstallationLevel1`).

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

## Releasing with the release tool

The steps above are what a package is. For a library you keep releasing, `scripts/TcLib.psm1` does
them for you: it reads the library's company, title, version and references from the `.plcproj`, so
nothing is typed twice. It needs Windows PowerShell 5.1 on a PC with TwinCAT XAE.

Set it up once: copy `scripts/TcLib.psm1` into your library's repository (or point at this one) and
add a `tclib.json` next to it, like [the one in this repo](tclib.json):

| Setting | What it is |
|---|---|
| `project`, `solution` | your library's `.plcproj` and the `.sln` that holds it |
| `nuspec` | the package definition; its folder (with `tools\`) is copied into each package |
| `packageId` | the package id, e.g. `MyCompany.TwinCAT.Lib.MyCustomLibrary` |
| `format` | `source` (default) ships the `.library`, so anyone can open the code; `compiled` ships a `.compiled-library`, so they can't. See the note on inline enums below |
| `signing` | `pfx` plus `passwordEnv` (the name of an environment variable holding the password; it asks if unset), or `thumbprint` of a certificate in your Windows store; `timestampServer` (default DigiCert) |
| `feed` | `source`: a folder, or a NuGet server URL plus `apiKeyEnv`; or `name` of a configured TcPkg source |
| `dependencies` | written by `Set-TcLibDependency`, see [Dependencies between libraries](#dependencies-between-libraries) |
| `output` | where packages are written (default `out`) |

**Inline enums in a compiled library.** XAE (tested on 3.1.4026.28) can't load a compiled library that
declares an enum inline, like `state : (IDLE, BUSY);`. It saves and installs the library without an
error, but every type in it is then unknown. One such variable is enough. Give the enum a name in its
own DUT instead. `Install-TcLib` and `Publish-TcLib` check for a library that loads empty, and refuse to
pack a `.library` file when the format is `compiled`.

Then, from the repository:

```powershell
Import-Module .\scripts\TcLib.psm1

Get-TcLib                         # company, title, version and the libraries it references
Set-TcLibVersion -Bump patch      # or minor / major, or -Version 1.4.0
Publish-TcLib -Push               # build, install, package, sign and push this version
```

`Publish-TcLib`:
1. compiles the library in XAE (headless) and stops on any compile error;
2. saves it as `out\<Title>_<Version>.library` (or `.compiled-library`) and installs it in XAE on this PC;
3. collects the four installed files and writes `tools\libraryinfo.ps1`;
4. writes the version and the dependency ranges into a copy of the nuspec, then packs it;
5. signs it with a timestamp;
6. with `-Push`, uploads it (or copies it into a folder feed). It refuses to replace a version
   that's already there: bump the version instead.

XAE rewrites the `.plcproj` and `.sln` when it closes (`ProgramVersion`, option blobs); the tool puts
both files back, so a release only changes what you meant to change. Commit the version bump (and
the generated `TcLib` folder, below) with your code.

`Install-TcLib` does steps 1–2 alone, to try a build before you release it.

## Dependencies between libraries

When library B uses library A, decide how B refers to A. TwinCAT has no version ranges of its own:
a reference is either one exact version or "newest" (`*`). The tool combines what TwinCAT does offer
into a range:

```powershell
Set-TcLibDependency MyBaseLibrary 1.1.0 -PackageId MyCompany.TwinCAT.Lib.MyBaseLibrary
```

This says "B works with A 1.1.0 and every later version up to the next breaking one", and does three
things:

1. **In B's project:** A becomes a *placeholder* whose default is 1.1.0 (a fixed reference is
   converted). A project that uses B gets A 1.1.0, unless it chooses another version of A in its
   placeholder resolution. Then that version is used for the whole project, B included, and B
   doesn't need rebuilding.
2. **In B's package:** a dependency on A's package with the range `[1.1.0, 2.0.0)`. The next breaking
   version is the next major, or for a 0.x library the next minor (0.10.3 accepts up to, not
   including, 0.11.0). Use `-Below` for a different limit, e.g. if A broke something in a minor.
3. **A compile-time guard in B** (`TcLib\TcLibRequires`): if a project resolves A to a version outside
   the range, the project fails to build, with an error that names B and A:

   ```
   [mylibraryb, 1.0.2 (My Company)]TcLibRequires(9) : error: C0032: Cannot convert type
   'MyBaseLibrary.TcLibVersion.NUMBER' to type 'UDINT (1001000..1999999)'
   ```

   The numbers are versions as `MAJOR*1000000 + MINOR*1000 + PATCH`: here B accepts 1.1.0 up to,
   not including, 2.0.0. The guard reads A's `TcLib\TcLibVersion` constants, which `Set-TcLibVersion`
   writes into every library it releases. For a dependency released without this tool (so without
   those constants), pass `-NoGuard`.

What this gives you (each case built in XAE, see [What was tested](#what-was-tested)):

| The project that uses B... | Result |
|---|---|
| doesn't mention A | A 1.1.0, B's default, even when newer versions of A are installed |
| resolves A to 1.2.0 | A 1.2.0 everywhere, B unchanged |
| resolves A to 1.0.0 or 2.0.0 | build fails on B's guard |
| references A itself as `*` | `*` picks the newest A for the whole project; if that's 2.0.0, the guard fails the build |

Without the guard, the last three cases build silently with a version of A that B was never meant to
run with. The guard is compiled in every project that uses B, because it carries
`{attribute 'linkalways'}` (a project otherwise only compiles the library objects it calls).

TcPkg resolves a range to its **lowest** version: installing B also installs A 1.1.0, which is
exactly B's default. A newer A gets installed only when someone asks for it, e.g. through a release set.

**One gap:** if a newer A in the range is already installed (say 1.2.0), TcPkg counts the dependency
as met and doesn't install 1.1.0. A project that doesn't mention A then fails to build, because B's
default isn't there:

```
[mylibraryb, 1.0.2 (My Company)]MyFunction(7) : error: C0046: Identifier 'MyBaseLibrary' not defined
```

Either resolve A to the installed version in the project (the second row of the table above), or
install the default as well: `tcpkg install MyCompany.TwinCAT.Lib.MyBaseLibrary=1.1.0`. Both were tested.

**Why not fixed references?** If B has a fixed reference to A 1.0.0 and a project pins A 1.0.1, the
project links both versions of A, and fails to build as soon as a type from A crosses between them.
That forces every library that uses A to be rebuilt for every release of A.

## Pinning a tested set

A release set pins an exact set of packages on a PC. It's a package with no files, only exact
dependencies:

```powershell
New-TcReleaseSet MyLibrariesRelease 2026.12.0 @{ 'MyCompany.TwinCAT.Lib.MyBaseLibrary' = '1.2.0'; 'MyCompany.TwinCAT.Lib.MyLibraryB' = '1.0.2' } -Push
```

`tcpkg install MyLibrariesRelease=2026.12.0` then installs exactly those versions. The hand-written
equivalent is in [`examples/release-set/MyLibrariesRelease.nuspec`](examples/release-set/MyLibrariesRelease.nuspec).
You can also export and import a list of installed packages (`tcpkg export`, `tcpkg import -i packages.config`).

Installing doesn't change a PLC project. A project that references a library as `*` (newest) picks
up whatever is installed. And when the set holds a newer dependency than a library's default (A 1.2.0
here, B's default is 1.1.0), the project must resolve A to it, or it hits the gap described in
[Dependencies between libraries](#dependencies-between-libraries). Pin the project too: resolve each placeholder to an exact version (the
Placeholders dialog, or "Set to effective version" on the References node), and commit that with
the project.

## Releasing by hand

Without the tool:

1. Change the version in your library project, save and install the library in XAE.
2. Run `scripts\collect-library.ps1` with the new version.
3. Set the new `<version>` (and any dependency ranges) in the `.nuspec`.
4. Pack and sign.

The previous package version stays on the feed, and installing the new one leaves the old library
version installed next to it (`AllowMultipleVersions`).

## Folder structure

```
├── README.md
├── .claude\skills\tcpkg-library-package\
│   └── SKILL.md                           # the same process as a checklist, for people and AI agents
├── tclib.json                             # release tool settings for the example library
├── scripts\
│   ├── TcLib.psm1                         # the release tool: version bumps, dependencies, build, pack, sign, push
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
    └── ...\MyCustomLibraryPlcProject\TcLib\
        └── TcLibVersion.TcGVL             # version constants, written by Set-TcLibVersion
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
- The release tool, on two scratch libraries: a base library released as 1.0.0, 1.1.0, 2.0.0 and 1.2.0
  (`Set-TcLibVersion` + `Publish-TcLib -Push`), and a library that uses it through
  `Set-TcLibDependency base 1.1.0` (package dependency `[1.1.0, 2.0.0)`). An application project was
  then built in XAE for every row of the table in [Dependencies between libraries](#dependencies-between-libraries),
  reading the versions actually compiled from XAE's compile info.
- `tcpkg install` without admin, after trusting the signing root: the range resolves to its lowest
  version, a release set installs its exact versions, and the gap above (a newer version installed
  first) breaks the default, as described.
- Hosted feeds: BaGetter in Docker, open and with a user and password. `tcpkg push` (directly and from
  `New-TcReleaseSet -Push`), list and install from each, a wrong API key, a duplicate version, and
  anonymous access to the protected feed.

Not tested: revocation (whether TcPkg refuses a revoked signing certificate), HTTPS in front of the
feed, and other NuGet servers such as GitHub Packages.
