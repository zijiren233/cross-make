# Dependency maintenance

This is the working procedure for the periodic maintenance of this tree: bringing the carried versions up to date, adding new versions, taking fixes from other projects, closing serious CVEs in the older libc versions, and proving the result with builds. The method in one sentence: look at what distributions and cross-build projects carry, port little, and build a few well chosen targets.

Use it for a periodic pass, when a component publishes a release, or when a carried version stops building. It assumes that you have used the build system (see the README) and know the layout of the repository. Paths are relative to the top of the tree.

## Contents

1. [Scope and deliverables](#1-scope-and-deliverables)
2. [Rules](#2-rules)
3. [Workflow](#3-workflow)
4. [How to reference](#4-how-to-reference)
5. [What to reference](#5-what-to-reference)
6. [Component notes](#6-component-notes)
7. [Background: where things live and how the build uses them](#7-background-where-things-live-and-how-the-build-uses-them)
8. [Troubleshooting](#8-troubleshooting)

## 1. Scope and deliverables

In scope:

- the version variables of the Makefile and of `scripts/targets.yaml`;
- the archives in `hashes/`;
- the patch directories in `patches/`;
- `scripts/update-glibc-patches.sh`, `scripts/update-glibc-217-centos.sh` and `scripts/update-gcc-patches.sh`;
- the settings of `litecross/Makefile.gcc` and of the workflows that a version change forces.

Deliverables:

- commits on a branch of a worktree, one change per commit (section 3.11);
- a report in four parts: what changed, the decisions with their reasons (including what was deliberately not done), one line per build, and the limits of the verification;
- no scratch inside the repository.

Out of scope is everything that changes neither a version, nor a patch, nor a build setting that a version change requires: feature work, refactoring of the build system, studies of the patch mechanism, and fixes from the upstream history that no reference project carries. They get their own changes. The forks of osxcross and cctools-port, which build the Darwin toolchains, are covered by `MAINTENANCE.md` in the osxcross fork.

## 2. Rules

Each rule is followed by its reason.

1. **Old versions are part of the product.** Users select versions through the environment, through a target entry, or through a target ID that names the glibc version. A version that is not the default still has to build. When a component moves on, the hash files and the patch directory of the old version stay.
2. **Port little.** Port a fix on your own initiative only when it repairs a build failure, produces wrong code that users hit, or closes a high or critical CVE (CVSS 7.0 and above). Everything else waits for the next release. Alpine works this way.
3. **A clean apply proves nothing.** Take a reference patch when the failure was reproduced, or when the defect was read in the code and the fix follows from it.
4. **Compare with distributions and cross-build projects, not with upstream history.** Their patch sets are filtered by what packaged builds needed. If none of them carries a fix, this tree does not need it.
5. **A release or a release-branch tracker beats single backports.** When a component has collected many fixes, move to the next release or refresh the tracker.
6. **Leave the musl patch sets alone.** They were selected from Alpine over the years; porting more of them wholesale risks interface changes between versions.
7. **Settle the rule for porting before the survey.** A rule changed midway reopens the decisions already made. Write it down with examples on both sides and have it agreed before the first reference patch is read.
8. **Two levels of verification.** An official fix that applies cleanly needs the apply test only. Anything written or adapted here needs a build.
9. **Follow the house conventions.** `scripts/build.sh` and the workflows define how a target is built; the git history defines the style of code, patch headers and commit messages.
10. **Commit with the configured identity, without trailers.** No local paths, account names or machine names in commits and patches. Do not push before the result has been reviewed.

## 3. Workflow

The table is the whole pass. The sections below have the details, and each ends with what marks it as done.

| Step | What you do | What you have at the end |
|---|---|---|
| [3.1](#31-prepare) | worktree, tools, free disk, the rule for porting | a clean branch |
| [3.2](#32-inventory) | list carried and published versions | the versions to bump or add |
| [3.3](#33-refresh-the-trackers) | refresh the glibc, binutils and GCC trackers | commits `chore: bump … patches` |
| [3.4](#34-survey-the-reference-projects) | apply-test the patches of the reference projects | the candidate table |
| [3.5](#35-check-the-tree-against-itself) | compare our patch directories version against version, lint | the list of lost or broken patches |
| [3.6](#36-bump-and-add-versions) | archives, hashes, patch directories, every place that names a version | commits `feat:` and `chore: bump …` |
| [3.7](#37-port-patches) | write and verify the patches worth carrying | commits `fix: backport …` |
| [3.8](#38-triage-cves) | two passes over the old glibc versions | commits `fix: backport … (CVE-…)` |
| [3.9](#39-regenerate-the-glibc-217-aggregate) | regenerate the aggregate if the c7 branch moved | one commit |
| [3.10](#310-verify) | lint, `flow`, builds | `rc=0` for every build |
| [3.11](#311-commit-and-report) | commits, cleanup, report | the report |

### 3.1 Prepare

```sh
git worktree add -b chore/deps-audit-<year>-<month> <path> HEAD
cd <path>
git status --short          # must print nothing
```

The main checkout stays on its branch and stays clean.

Check before you start:

- GNU make and GNU patch (`gmake`, `gpatch` on macOS), Python 3, `curl`, `git`, `rpm2cpio` for section 3.9.
- Free disk space. One build takes about ten gigabytes; the apply tests of section 3.4 extract every tarball once.
- On macOS, a case-sensitive volume for the work directories and for the output directory. glibc 2.39 and later cannot be patched on a case-insensitive filesystem (section 8), and eight headers of the Linux kernel differ in case only, which a case-insensitive volume merges into one file (`xt_MARK.h` and `xt_mark.h` and the like).
- The host prerequisites of the builds are the package lists of the Linux and macOS jobs in `.github/workflows/single-target.yml`.

Done when `git status --short` prints nothing in both checkouts and the rule for porting is written down.

### 3.2 Inventory

The hash files are the truth about what the tree can download:

```sh
ls hashes | grep '^gcc-' | sed -E 's/^gcc-//; s/\.tar\.(xz|bz2|gz)\.sha1$//' | sort -V
sed -n '/^defaults:/,/^targets:/p' scripts/targets.yaml
grep -nE '^[A-Z_]+_VER = ' Makefile
ls patches
```

Compare with what each component publishes (section 5.1). Compare per series, not only at the default: the audit of 2026-12 found that GCC 9 to 13 had each ended with a release the tree lacked (9.5.0, 10.5.0, 11.5.0, 12.5.0, 13.5.0), and the second look before the commit found binutils 2.46.1, the last release of its series, and FreeBSD 15.2. The package of a series in Debian names its last release. The directories of a FreeBSD release are named `<version>-RELEASE`; a pattern for bare version numbers skips the component without a word, so make sure the inventory prints a line for every component. Note the archive format of a new version when you note the version: GCC, mpfr, mpc, binutils and the NetBSD sets changed formats between versions. Not every component moves on.

Check that the Makefile and `targets.yaml` agree on the defaults; they have drifted before.

Done when you have three lists: versions to bump, versions to add, and components that are current.

### 3.3 Refresh the trackers

The trackers are official fixes, generated, and need the apply test only (rule 8):

```sh
scripts/update-glibc-patches.sh                      # all versions, or: 2.31 2.44
```

The glibc script clones the upstream and the Debian repositories and writes `git-updates.patch` and the `debian-*` files for each version. For versions whose branch is frozen the output is byte-identical, so the commit shows what moved. It imports only `any/submitted-*.patch` and `any/git-*.patch` from Debian, not `.diff` files and not the security branches; those are read by hand in section 3.8. Commit as `chore: bump glibc patches`.

The binutils tracker is made by hand, in a clone of binutils that has the tag and the branch:

```sh
git diff binutils-2_47 origin/binutils-2_47-branch > <tree>/patches/binutils-2.47/git-updates.patch
```

It is dropped when the next release is out.

The tracker of GCC 16.2.0 is a list of commits: the branch regenerates `gcc/configure` and touches files that patches of the tree touch too, so a plain `git diff` does not apply. `patches/gcc-16.2.0/git-updates.patch` carries every commit of the branch after the release, one section per commit in the order of the branch, with the message of the commit and the part of its change that lies in what the tree builds: the C and C++ front ends, the middle end, aarch64, arm, x86, riscv and LoongArch, libstdc++ and libgcc. The other front ends and targets, testsuites, manuals, message catalogs and ChangeLogs stay out. The comment lines at the top list the commits.

```sh
GCC_GIT=<clone that has the tag and the branch> scripts/update-gcc-patches.sh 16.2.0
```

Without `GCC_GIT` the script fetches the tag and the branch into a temporary clone. It extracts the release from `sources/`, applies the other files of the patch directory the way the Makefile does, and writes the sections that apply without fuzz on that tree. It names the commits it left out: those whose change a standalone patch of the directory already carries (the `CVE-*.diff` and `PR*.diff` files), and any that does not apply, which also makes it exit with an error. A commit of the second kind lacks one that is not there, or is at odds with a patch of the tree: read it before the file is committed.

The list is complete on purpose. A list of the wrong-code and crash fixes alone was tried first: every section applied cleanly, and the compiler did not build, because four of them needed a fifth that the list had left out. Nothing in the patches showed it. The release branch takes fixes only, and upstream builds and tests its tip for every target, so the whole delta of these directories is the state with the fewest surprises. Debian's GCC package carries the release branch this way too (`git-updates.diff`). The file is dropped when 16.3.0 is out.

After the refresh, run `flow` (section 4.4) on the directory: a tracker can make a standalone patch redundant, which then shows as `Reversed (or previously applied) detected`. Compare the branch heads with the trackers once more before the commit. While the audit of 2026-12 was under way, the four maintained glibc branches took the two CVE fixes it had just backported to 2.41 to 2.44, and the backports of those four versions had to go. `git ls-remote` is enough for the comparison.

### 3.4 Survey the reference projects

1. Fetch the patch directories of the reference projects (section 4.3).
2. For each component version, apply-test every reference patch on a tree that carries our patches (section 4.4).
3. Classify each result and fill the candidate table (sections 4.5 and 4.6).

Run the comparison over the versions users can select, not only over the default: CI builds the default only, and that is where the old defects sit.

Done when the candidate table has a decision for every row.

### 3.5 Check the tree against itself

Patches get lost when a directory is copied to a new version and sorted by hand. Compare each patch directory with its neighbours in both directions: nothing lost towards the older versions, nothing kept that the release contains.

Then run the two lint checks of section 3.10 over all patch files. No CI job runs them, so defects in patch sets that CI never builds stay unseen.

Done when the lint prints `0 with findings` and the lost patches are back.

### 3.6 Bump and add versions

1. Download the new archive and verify it against the publisher's signature or digest (section 6.1).
2. Add `hashes/<archive>.sha1` with the line `<sha1>  <archive>`. Leave the hash files of the old versions in place. For the BSD sets, add every architecture.
3. Prepare `patches/<component>-<version>/` from the nearest version (section 6.2).
4. Change the version everywhere it is written. There are more places than one expects:
   - the default in the Makefile;
   - the `defaults:` block of `scripts/targets.yaml`;
   - the pins of individual targets in `targets.yaml` (`GCC_VER`, `GLIBC_VER`, `NETBSD_VER`, `FREEBSD_VER`), decided one by one;
   - version lists in scripts, such as `GLIBC_VERSIONS`;
   - rules that depend on the version or the archive format: the download rule of a NetBSD set that changed format, the zlib rule that reads the version from the archive name;
   - the `ID` entries of a new glibc version in `targets.yaml`.

   The pins of the targets are the lines that get missed.
5. Check that the build can resolve the new version:

   ```sh
   scripts/sources.sh list            # every printed archive must have a hash file
   scripts/sources.sh list -T <id>    # for the targets that use the component
   scripts/sources.sh cache-key       # note the new key
   gmake -n TARGET=x86_64-linux-musl SOURCES=$PWD/sources $PWD/gcc-16.2.0.orig
   ```

   The `.orig` rules are anchored at an absolute path, so the target must be absolute.
6. Lint and `flow` over the new patch directory, for every kind of target it serves.
7. Build in a fresh build directory (section 3.10). A build directory keeps its `config.mak` with the versions it was configured with, and its `src_*` symlinks point at the old sources.
8. Commit: `feat: bump <component> to <version>` or `chore: bump <component> version`, with what was built.

glibc has its own step 3: add the version to `GLIBC_VERSIONS` in `scripts/update-glibc-patches.sh`, run the script with the version as its argument, then sort the other files of the previous version with `try` on a tree that has the new tracker. Keep `i386-fix-rtld_hidden_def-without-HAVE_GCC_IFUNC.diff` on every version from 2.38 on: the tracker itself creates the file with the unfixed macros, and the fix has not reached any release branch.

### 3.7 Port patches

Before writing anything, apply rule 2. Then take the patch from the project that maintains the same version, in this order: the upstream fix commit (the code part only), the Debian or Fedora branch for the version, then the nearest other version.

Header of a patch written here: a title line, a blank line, a short explanation of the failure, a blank line, and the source. The source line is `Backported from: <commit>[, <commit>...]` for a CVE backport and `Patch-Source: <url>` for other upstream fixes. A patch taken unchanged keeps the header of its source; an Alpine patch keeps its text and gets a line with the aports commit.

```text
Include isl/val.h in the graphite header

GCC 6 includes isl/val_gmp.h for the declarations of the isl_val
functions. Current isl releases declare only the mpz conversion functions
in that header, so the compiler stops with 'isl_val_free' was not declared
in this scope in graphite-isl-ast-to-gimple.c.

--- a/gcc/graphite.h
+++ b/gcc/graphite.h
...
```

Rules for the file:

- Next number of the directory and a short description. Keep the extension of the series; CVE backports in the glibc directories are named `z-CVE-<id>-<description>.patch`.
- The suffix `-musl.diff` or `-mingw.diff` when the change must not reach the other kinds of targets (section 7.3).
- The library part only. Tests, manual pages and NEWS entries stay out unless the tree builds them.
- A trailing newline, and hunk headers produced by `diff -u`, never counted by hand. A wrong count is tolerated by some `patch` versions and rejected by the one in the CI image.
- A note in the header when the patch was adapted from another version.
- Commit ids that exist upstream. Check each one against a clone before committing.

Read the patch once more as code before you commit it.

Verify: `flow` passes for every kind of target and on every version the file is added to; the added lines are in the patched tree; the target that failed builds. Commit as `fix: backport <what> to <where>`.

### 3.8 Triage CVEs

glibc 2.17 to 2.44 are carried, and the release branches stop receiving fixes after about two years. Close the high and critical CVEs (CVSS 7.0 and above); medium and lower stay open on purpose.

Sources: the `advisories/` directory of glibc (fix commits), NVD (scores), the Debian glibc suite branches and the Ubuntu glibc package (backports written for old code). Section 5.2 has the addresses.

What the tree already carries, one line per CVE:

```sh
ls patches/glibc-*/z-CVE-* | sed -E 's|patches/glibc-([0-9.]+)/z-(CVE-[0-9]+-[0-9]+).*|\2 \1|' | sort | awk '{v[$1]=v[$1]" "$2} END {for (c in v) print c":"v[c]}' | sort -t- -k2,2n -k3,3n
```

Run two passes; each finds what the other misses:

1. **Driven by the distributions.** For every carried version, apply-test the CVE patch series of the matching Debian and Ubuntu branch, in series order, on a tree that carries our patches. Try the series of our own version first, then the nearest lower release, then the nearest higher. Record per version what applies strictly and what applies with fuzz.
2. **Driven by the advisories.** For every advisory, apply-test each fix commit forward and in reverse, file by file, on the fully patched tree of every version. Forward success means missing; reverse success means present.

Cover all years and start with the version that has no release branch, 2.17: the advisories exist since 2023 only, and for the oldest versions the series of the distributions match no longer.

For one CVE:

1. Get the fix commits from the advisory, or from the Debian or Ubuntu patch when there is no advisory. Advisories can be rejected; check `Rejected-Date`.
2. Is the carried version in the vulnerable range?
3. Is the fix on the release branch? Then the tracker has it and `try` answers `have`.
4. If not, take the code part of the fix or the distribution's patch, adapt it to the older code, and write it as `z-CVE-<id>-<description>.patch` into every vulnerable version.
5. Verify as in section 3.7 and build one affected version.

A reference clone of glibc helps with steps 2 to 4. In a partial clone, set `GIT_NO_LAZY_FETCH=1` when you only ask whether a commit exists.

What to expect:

- Some fixes consist of several commits or need a companion change that the advisory does not name. Compare the added lines with the tree.
- 2.17 needs real adaptation. Its code is from 2012, and Red Hat backported many later fixes into it: decide by the code and the aggregate, not by the version number of the advisory.
- Fixes that touch only `nscd/` are of no interest; nscd is not built.
- A tree that carries the same fix in another form shows `fail`. Compare the code, not the status.
- CentOS Stream is no patch source: its history is one linear series.

The same two passes work for the libstdc++ CVEs of GCC and for binutils.

### 3.9 Regenerate the glibc 2.17 aggregate

glibc 2.17 has no release branch. Its fixes come from Red Hat: the c7 branch of the glibc package repository in the CentOS archives holds close to a thousand patches against a custom 2.17 source. `scripts/update-glibc-217-centos.sh` applies all of them and writes the result as one patch, `patches/glibc-2.17/centos7-all.patch`. The `z-*` files of the directory are written here and apply on top of it.

Run the script when the c7 branch has moved. It needs `rpm2cpio`. Then:

1. It reports how many patches it applied and `Failed: 0`. A failure means the spec changed its patch list.
2. The new aggregate differs from the old one only where the spec changed. Compare the two file by file, not line by line. The script below splits at `diff --git` lines:

   ```python
   #!/usr/bin/env python3
   # Compare two aggregate patches file by file.
   import difflib
   import sys

   def sections(path):
       out, key, cur = {}, None, []
       for line in open(path, encoding="latin-1"):
           if line.startswith("diff --git "):
               if key:
                   out[key] = cur
               key, cur = line.split(" b/")[-1].strip(), []
           elif key:
               cur.append(line)
       if key:
           out[key] = cur
       return out

   old, new = (sections(p) for p in sys.argv[1:3])
   print("files: %d old, %d new" % (len(old), len(new)))
   for name, keys in (("only old", set(old) - set(new)), ("only new", set(new) - set(old))):
       for k in sorted(keys):
           print("%-9s %s" % (name, k))
   for k in sorted(set(old) & set(new)):
       a = [l for l in old[k] if not l.startswith("index ")]
       b = [l for l in new[k] if not l.startswith("index ")]
       if a != b:
           n = sum(1 for l in difflib.unified_diff(a, b, n=0, lineterm="")
                   if l[:1] in "+-" and l[:3] not in ("+++", "---"))
           print("differs   %-40s %d lines" % (k, n))
   ```

3. The standalone patches still apply. The script prints `WARNING: <file> is now part of centos7-all.patch, remove it` for one that the aggregate now carries; delete that file.
4. `flow glibc-2.17 <sources-dir> gnu` passes and `x86_64-linux-gnu-2.17` builds.

The spec applies eleven patches in the form `%patch -P NNN` in addition to the usual `%patchNNN`; the script parses both.

### 3.10 Verify

**Lint.** Two checks over every patch file, before the first build:

```sh
for f in patches/*/*; do [ -n "$(tail -c1 "$f")" ] && echo "$f"; done
python3 -I lint.py patches/*/*
```

```python
#!/usr/bin/env python3
# Report patch files that do not end with a newline, and hunks that have
# fewer lines than their header announces. Unified diffs only.
# usage: lint.py <patch-file>...
import re
import sys

HEAD = re.compile(rb"^@@ -(\d+)(?:,(\d+))? \+(\d+)(?:,(\d+))? @@")


def problems(path):
    data = open(path, "rb").read()
    out = [] if data.endswith(b"\n") else ["no newline at the end"]
    lines = data.split(b"\n")
    if lines[-1] == b"":
        lines.pop()
    i = 0
    while i < len(lines):
        m = HEAD.match(lines[i])
        if not m:
            i += 1
            continue
        old, new = int(m.group(2) or 1), int(m.group(4) or 1)
        first = i
        i += 1
        while i < len(lines) and (old or new):
            c = lines[i][:1]
            if c in (b" ", b""):
                old -= 1
                new -= 1
            elif c == b"-":
                old -= 1
            elif c == b"+":
                new -= 1
            else:
                break
            i += 1
        if old or new:
            out.append("hunk at line %d has fewer lines than its header" % (first + 1))
    return out


bad = 0
for path in sys.argv[1:]:
    notes = problems(path)
    if notes:
        bad += 1
        print("%s: %s" % (path, "; ".join(notes)))
print("%d files, %d with findings" % (len(sys.argv) - 1, bad))
sys.exit(1 if bad else 0)
```

**Apply test.** `flow` (section 4.4) over every changed patch directory, for every kind of target it serves: `rc=0`, and the same files under `with fuzz` as before the change. Run `flow` over the untouched directories at the start of the pass and keep that output as the baseline. A directory whose archive is no longer published cannot be tested; `binutils-397a64b3` is one.

**Builds.** Build what the change can reach, and nothing more: a few key targets, plus one complete GCC build and one complete clang build, never all combinations of target and host. A toolchain takes about twenty minutes on one machine; the full matrix would take more than a week and is built by CI only.

| Change | Build |
|---|---|
| GCC, its in-tree libraries, a shared GCC patch | default GCC on one musl and one glibc target; the newest GCC; the oldest GCC that still builds (section 6.3) |
| `litecross/Makefile.gcc`, `scripts/build.sh`, a GCC patch that touches a file of the host side | one native and one Canadian toolchain (below) |
| glibc version, glibc patches | one `-<version>` ID for the version; `x86_64-linux-gnu-2.17` when the aggregate changed |
| NetBSD | all six NetBSD targets: the sysroot handling differs per architecture |
| FreeBSD, mingw-w64 | one target of the family |
| `freebsd-netbsd-pie-startfiles.diff`, `static-link-not-pie-freebsd.diff`, `static-link-not-pie-netbsd.diff`, or a GCC version whose `config/freebsd-spec.h`, `config/netbsd-elf.h` or PIE macros of its `gcc.c` differ from the ones of the version before | one FreeBSD and one NetBSD target with that version: a link without options has to take `Scrt1.o` or `crt0.o`, `crtbeginS.o` and `crtendS.o`, and `-static` an executable that is not position independent, with `crtbeginT.o` (section 6.3) |
| musl | one musl target |
| LLVM, zlib, zstd, libxml2 | the clang toolchain (`-T clang`) |
| `scripts/darwin-host-wrappers.sh`, `CMAKE_OSX_ARCHITECTURES` in the clang build | the clang toolchain of `darwin-x86_64` (section 7.6) |

The command line is the one CI uses, without `-a` (no release archive) and with a job count:

```sh
scripts/sources.sh download -S sources -T x86_64-linux-musl
scripts/build.sh -LDP -c gcc-16 -x g++-16 -S sources -R orig -o dist -j 5 -T x86_64-linux-musl
```

`-c` and `-x` select the host compiler (needed on macOS). To build with another version of a component, set the variable in the environment; a `GCC_VER` of the target entry of `targets.yaml` wins over the environment:

```sh
GCC_VER=15.3.0 scripts/build.sh -LDP -c gcc-16 -x g++-16 -S sources -R orig -o dist -j 5 -T x86_64-linux-gnu
```

A build passes when `build.sh` prints `build cross <target> success` and `gcc smoke OK`; the clang toolchain prints `build clang toolchain success` after its link tests. Read the log for `error:` lines even then, and compare them with the log of a build that is known to be good. On macOS, check the host executables with `vtool -show-build` for `minos` and `otool -L` for dynamic libraries outside the system.

Rules for running several builds:

- Never let two builds download into the same empty sources directory. The download rules work in `<archive>.tmp` directories, and two makes that want the same archive collide (`SOURCES FAILED`).
- Do not touch the archives of a sources directory while a build uses it; make extracts an archive again whenever its time stamp is newer than the patched tree, and the failures look like broken patches.
- Check the free space before every build, and run verification and builds one after the other when they share a disk.
- One work directory per run, and a bounded number of parallel jobs.
- Judge a run by its own log, not by a status file that an earlier run of the same name left behind.

**The three build modes.** GCC is built in three modes, and a cross build alone does not show what a change does to the other two:

| Mode | Arguments | The product runs on | The sources of GCC are compiled by |
|---|---|---|---|
| cross | `-T <target>` | the machine | the compiler of the machine |
| native | `-N -T <target>` | the target | the cross toolchain of the target |
| Canadian | `-H <host> -K -T <target>` | the host | the cross toolchains of the host and of the target; for a macOS host the wrappers over the tools of Xcode (section 7.6) |

Patches are chosen by the target in all three (section 7.3), and the host side of GCC is compiled against the headers of the host, which is the machine, the target and `<host>` in turn (section 7.4). Two kinds of patch need a look for that reason:

- A patch that exists because of the headers of one system needs no target suffix when a file of the host side is among those it fixes. With a suffix, a build whose host has those headers skips it for every other target. List the suffixed patches that touch the host side before the builds.
- A patch that makes the sources compile is tried against the compiler of the machine only. The other two modes compile with an installed cross toolchain, with the `g++` of an Alpine container for the build tools in CI (section 7.6), so the builds below try such a patch against those.

CI builds the two modes for the default GCC version, with the cross toolchains that the same run has built for the tag. Do the same locally:

1. Build the cross toolchains of the target and of one host into one dist directory. On macOS, take a Linux host or a Windows host, whose system is not the machine's, or the macOS host `x86_64-apple-darwin`, for which `build.sh` makes the wrappers over the tools of Xcode when it finds no cross compiler of that name (section 7.6).
2. Build the native toolchain (`-N -T <target>`) and a Canadian one (`-H <host> -K -T <target>`). `-K` takes a cross toolchain from the dist directory before one in `PATH`, as the native build does, so a cross compiler of the same name from a package manager does not get in the way.
3. For another GCC version than the default, build the cross toolchains of that version under a `CROSS_DIST_NAME_SUFFIX` and pass the suffix to the two builds. The target libraries are compiled by the cross toolchain that the build finds, and it has to be of the GCC version being built: `build.sh` prints the two versions when it is not (section 8). A second product of the same kind for the same target needs another `NATIVE_DIST_NAME_SUFFIX` or `CANADIAN_DIST_NAME_SUFFIX`.

`build.sh` prints `build native <target> success` and `build canadian cross <target> success`. For a macOS host it also checks that every Mach-O file of the dist is of the architecture of the host, and it runs nothing of the products: compile and run a C and a C++17 program with each product where it runs, in a container of its architecture or in Wine for a Windows host, before the report calls it built. On an arm64 machine, the Wine 10.0 of Debian runs x86_64 Windows programs by interpretation only, and the first start of a prefix did not finish in five minutes. Take an x86_64 container under the emulator instead.

State the limits in the report. A build proves that the toolchain compiles and links a hello world for the target, on the hosts that were built. Every other host is outside what a local pass can see; CI builds the matrix.

### 3.11 Commit and report

One bump per commit, one kind of fix per commit, build changes apart from patches. The subjects of the history:

- `chore: bump <component> patches` for a tracker refresh;
- `feat: update <component> to <version>`, `feat: bump <component> to <version>` and `chore: bump <component> version` for version changes;
- `fix: backport <what> to <where>` for ports;
- `fix: drop <patch>, <why>` for removals.

The body says why, and what was built. Example:

```text
fix: include isl/val.h in the graphite header of gcc 6.5.0

gcc takes the isl_val and isl_multi_val declarations from isl/val_gmp.h,
which current isl releases no longer provide, so the build stopped with
"isl_val_free was not declared in this scope" in
graphite-isl-ast-to-gimple.c. This happened with the previous isl 0.27
as well.

x86_64-linux-musl builds with GCC 6.5.0.
```

Two checks before you hand the branch over; the first must print one line, the second none:

```sh
git log --format='%an <%ae>' <base>..HEAD | sort -u
git log <base>..HEAD | grep -i -E 'co-authored|signed-off|generated|assisted|/Users/|/home/'
```

Git habits:

- Before rewriting a branch, keep the old head under a ref (`git update-ref refs/backup/before-trim HEAD`), then rebuild with cherry-picks.
- `git commit --amend` takes whatever else is staged.
- `git diff --no-index` exits with 1 when the two trees differ, which ends a script that runs with `set -e`. `git archive` leaves out the files that `.gitignore` names, `config.mak` among them.

Delete the build directories, the downloaded sources and the scratch files at the end.

The report has four parts: what changed, the decisions with their reasons (including what was deliberately not done), one line per build, and the limits of the verification.

## 4. How to reference

### 4.1 What a reference is for

A reference is a project that builds or packages the same component for the same kind of user. It answers one question: is there a fix that it carries and this tree lacks? What changed upstream is a different question, and too large to read; the trackers of section 3.3 take care of the release branches.

### 4.2 Which reference for which question

| Tier | Projects | Use |
|---|---|---|
| 1 | Alpine `aports`, crosstool-NG, Buildroot, OpenWrt, llvm-mingw, the Homebrew cross toolchains for macOS, OpenEmbedded Core | They build the same kind of thing. They decide what a small, working set of patches looks like, and they set the defaults worth comparing with ours. |
| 2 | MSYS2 `MINGW-packages`, Gentoo, Fedora dist-git, Arch Linux packaging, Debian (`gcc`, `binutils`, `glibc`), the Ubuntu glibc package, the original musl-cross-make | They maintain the same versions. They supply patches written for the version, and the CVE backports. |
| 3 | nixpkgs, Wolfi, CentOS Stream glibc | Versions only. CentOS Stream glibc is no patch source. |

Expect a few URLs to fail each time: repositories move or close (the xPack GCC and binutils repositories are gone), and hosts answer scripted requests with 401, 404 or 418. Keep the list of URLs in a file, log every clone, and work with what arrives.

### 4.3 Fetch

A sparse, shallow clone keeps the cost low even for nixpkgs or Gentoo:

```sh
git clone --depth 1 --filter=blob:none --sparse <url> <dir>
git -C <dir> sparse-checkout set --cone <path> [<path> ...]
git clone --depth 1 -b bookworm-security https://salsa.debian.org/glibc-team/glibc.git <dir>
```

Where the patches are kept:

| Project | Repository | Patches |
|---|---|---|
| Alpine | `alpinelinux/aports` | `main/<package>/*.patch`, listed in the `APKBUILD` |
| crosstool-NG | `crosstool-ng/crosstool-ng` | `patches/<component>/<version>/`; versions under `packages/` |
| Buildroot | `buildroot/buildroot` | `package/<component>/` |
| OpenWrt | `openwrt/openwrt` | `toolchain/<component>/patches/` |
| OpenEmbedded Core | `openembedded-core` | `meta/recipes-*/.../*.patch` |
| MSYS2 | `msys2/MINGW-packages` | `mingw-w64-<component>/<name>.patch` |
| Gentoo | `gentoo/gentoo` and `gentoo/gcc-patches` | one directory per GCC version in `gcc-patches` |
| Fedora | `src.fedoraproject.org/rpms/<package>` | one `*.patch` per fix, listed in the spec file |
| Arch | `gitlab.archlinux.org/archlinux/packaging/packages/<package>` | PKGBUILD and patches |
| Debian GCC | `toolchain-team/gcc` on salsa | `debian/patches/` on branch `gcc-<N>-debian` (16 is on `master`); the release-branch fixes are collected in `git-updates.diff` |
| Debian binutils | `toolchain-team/binutils` | `debian/patches/` on branch `binutils-<version>` |
| Debian glibc | `glibc-team/glibc` | `debian/patches/` on the suite branches (`bookworm-security`, ...) |
| Ubuntu glibc | the glibc package on Launchpad | `debian/patches/` on `ubuntu/<suite>-security` and `-updates` |
| musl-cross-make | `richfelker/musl-cross-make` | `patches/`, `litecross/` |

### 4.4 Test a reference patch

Build a tree that carries our patches, the way the Makefile does, then apply-test the reference patch on it. The two functions below do that. Run them from the top of the tree with bash; they need GNU `patch`. On macOS, set `FLOW_ROOT` to a directory on a case-sensitive volume.

```sh
# Apply a patch directory the way the Makefile does: every file in name
# order, minus the files the target kind excludes, as one run of patch -p1.
# Leaves the patched tree in $FLOW_WORK/src for further apply-tests.
# Do not pipe the output, or the tree variable is lost.
flow() { # flow <component-version> <sources-dir> [musl|gnu|mingw|freebsd|netbsd]
  local set=$1 src=$2 flavour=${3:-gnu} skip archive rc
  case $flavour in
    musl)    skip='-mingwhost\.diff$|-mingw\.diff$|-gnu\.diff$|-freebsd\.diff$|-netbsd\.diff$|-nonmusl\.diff$' ;;
    mingw)   skip='-musl\.diff$|-gnu\.diff$|-freebsd\.diff$|-netbsd\.diff$|-nonmingw\.diff$' ;;
    freebsd) skip='-mingwhost\.diff$|-mingw\.diff$|-gnu\.diff$|-musl\.diff$|-netbsd\.diff$|-nofreebsd\.diff$' ;;
    netbsd)  skip='-mingwhost\.diff$|-mingw\.diff$|-gnu\.diff$|-musl\.diff$|-freebsd\.diff$|-nonetbsd\.diff$' ;;
    *)       skip='-mingwhost\.diff$|-mingw\.diff$|-musl\.diff$|-freebsd\.diff$|-netbsd\.diff$|-nongnu\.diff$' ;;
  esac
  [ -d "patches/$set" ] || { echo "$set: no such patch directory"; return 2; }
  archive=$(ls "$src/$set".tar.xz "$src/$set".tar.gz "$src/$set".tar.bz2 2>/dev/null | head -1)
  [ -n "$archive" ] || { echo "$set: no archive in $src"; return 2; }
  FLOW_WORK=$(mktemp -d "${FLOW_ROOT:-/tmp}/flow.XXXXXX")
  mkdir "$FLOW_WORK/src"
  tar -xf "$archive" -C "$FLOW_WORK/src" --strip-components=1
  ls "patches/$set" | LC_ALL=C sort | grep -Ev -e "$skip" |
    while read -r p; do cat "patches/$set/$p"; done > "$FLOW_WORK/all.patch"
  (cd "$FLOW_WORK/src" && patch -p1 --no-backup-if-mismatch < "$FLOW_WORK/all.patch") > "$FLOW_WORK/apply.log" 2>&1
  rc=$?
  echo "$set ($flavour): rc=$rc, $(grep -c 'patching file' "$FLOW_WORK/apply.log") files patched, $(grep -c 'with fuzz' "$FLOW_WORK/apply.log") hunks with fuzz"
  awk '/^(patching file|The next patch would create the file )/{f=$NF; sub(/,$/,"",f)}
       /with fuzz|FAILED|Reversed|not a regular file|malformed|unexpectedly ends|can.t find file/{print "  " f ": " $0}' "$FLOW_WORK/apply.log" | head -30
  return $rc
}

# Status of a reference patch on the last flow tree. Tries -p1 first and
# falls back to -p0 for a patch whose paths already start at the top of the
# component.
try() { # try <patch-file>
  local p=$1 t=$FLOW_WORK/src level
  for level in 1 0; do
    if   patch -d "$t" -p$level -R -s --dry-run -F0 <"$p" >/dev/null 2>&1; then echo "have (-p$level)";  return; fi
    if   patch -d "$t" -p$level    -s --dry-run -F0 <"$p" >/dev/null 2>&1; then echo "ok (-p$level)";    return; fi
    if   patch -d "$t" -p$level    -s --dry-run -F2 <"$p" >/dev/null 2>&1; then echo "fuzz (-p$level)";  return; fi
  done
  echo "fail"
}
```

Save the two functions in a file outside the tree and load it:

```sh
. <path-to>/flow.sh
flow musl-1.2.6 <sources-dir> musl
try <reference-repo>/main/musl/0001-some-fix.patch
rm -rf "$FLOW_WORK"
```

The archive lookup names the three extensions on purpose: a sources directory also collects leftovers such as `<archive>.tar.gz.d`.

### 4.5 Read the status

`try` prints the status and the strip level that worked, `have (-p1)` or `ok (-p0)`.

| Status | Meaning | Action |
|---|---|---|
| `have` | the reverse applies cleanly: the change is in the tree | nothing |
| `ok` | applies cleanly: the tree does not have it in this form | read it, then apply rule 2 |
| `fuzz` | applies with fuzz: same change, older or newer context | as `ok`; adapt if you take it |
| `fail` | the hunks do not fit: different code, usually another version | ignore, unless it is a CVE fix |

What the status does not tell you:

- `ok` does not prove that the change is missing. `1002-elf.h-add-typedefs-for-Elf-_Relr.diff` of musl 1.2.4 still applies to a patched 1.2.6 tree that has the two typedefs. Read the code before you take anything.
- `have` is meaningless for a patch that only deletes lines: its reverse applies whether or not the deletion was made. An insertion that is already present often reports `fuzz`.
- A reference patch that touches files this tree does not build is of no interest: the Ada, D and Go front ends, gold, gdb, nscd, the Hurd, the sanitizers.
- Distribution policy is not a fix, and it is the most common wrong pick: page size and alignment choices, fortify and format-security defaults, poisoned system directories, reproducible-build changes, packaging helpers, options that only make sense with the rest of that distribution's configuration.

### 4.6 Record the decisions

One table for the whole pass, one row per candidate:

| Column | Content |
|---|---|
| Component and version | where it would go |
| Project | where the patch comes from, with the path |
| Status | `have`, `ok`, `fuzz`, `fail` |
| Defect | what breaks, in one line |
| Evidence | reproduced with ..., or read in `<file>` |
| Decision | port, skip, already covered, next release |
| Commit | once done |

The table is the evidence for the report and spares the next pass the same reading. Rows without evidence stay rows without a port (rule 3).

## 5. What to reference

### 5.1 Components

| Component | Releases | Take from the references |
|---|---|---|
| GCC | `https://ftp.gnu.org/gnu/gcc/`, branch `releases/gcc-<N>` on `gcc.gnu.org` | the release-branch tracker (section 3.3), which Debian's GCC package also carries as `git-updates.diff` ("Update to git <date> from the gcc-<N> branch"); Alpine `main/gcc` for what a minimal set looks like and for the patches dropped at an upgrade; Debian `gcc-<N>-debian` and Fedora for libstdc++ fixes and backports of the same version; OpenEmbedded Core for CVE backports; crosstool-NG for cross-build fixes of old versions; MSYS2 for the mingw-only fixes; the original musl-cross-make for changes to the build system |
| binutils | `https://ftp.gnu.org/gnu/binutils/`, branches on sourceware | the release-branch tracker; Debian branches for crashes in old versions; crosstool-NG for the DWARF fix in 2.35; OpenEmbedded Core for CVE backports; MSYS2 for the mingw-only `ld` fixes |
| glibc | `https://ftp.gnu.org/gnu/glibc/`, branches on sourceware | the release-branch tracker; the advisories; Debian and Ubuntu for CVE backports and fixes to old versions; for 2.17 the CentOS 7 patch stack |
| musl | `https://musl.libc.org/` | Alpine `main/musl`, and only what Alpine carries (rule 6) |
| mingw-w64 | `https://sourceforge.net/projects/mingw-w64/` | llvm-mingw for the configuration; MSYS2 and Fedora `mingw-*` for patches |
| Linux | `https://cdn.kernel.org/pub/linux/kernel/` | Alpine `main/linux-headers` |
| gmp, mpfr, mpc | `https://ftp.gnu.org/gnu/` | Debian; the signed tarballs |
| isl | `https://libisl.sourceforge.net/` | Debian |
| LLVM | `https://github.com/llvm/llvm-project/releases` | Alpine `main/clang`, Fedora `llvm` |
| FreeBSD | `https://download.freebsd.org/ftp/releases`, archive on `archive.freebsd.org` | none |
| NetBSD | `https://ftp.netbsd.org/pub/NetBSD/` | none |
| zlib, zstd | their GitHub releases | Debian, Alpine |
| libxml2 | `https://download.gnome.org/sources/libxml2/` | Alpine |
| config.sub, config.guess | `https://git.savannah.gnu.org/git/config.git`, mirror `https://github.com/GitMirroring/config` | none; compare the pin with `git ls-remote <mirror> HEAD` |

### 5.2 CVEs

| Need | Source |
|---|---|
| Fix commits and the vulnerable range of a CVE in glibc | `advisories/GLIBC-SA-*` in the glibc repository, since 2023 |
| Scores | NVD, `https://services.nvd.nist.gov/rest/json/cves/2.0?cveId=<id>`, about one request per six seconds without a key |
| Backports written for old glibc | Debian `glibc-team/glibc` (suite branches) and the Ubuntu glibc package: single files `CVE-<id>.patch`, some with prerequisites `CVE-<id>-pre1.patch` and parts `-1`, `-2` |
| libstdc++ CVEs | the `gcc-<N>-debian` branches, Fedora `gcc`, OpenEmbedded Core |
| binutils CVEs | OpenEmbedded Core, Fedora `binutils` |

### 5.3 The tree itself

The neighbours of a version are a reference too. Before a patch directory is sorted by hand, list what the directories around it carry:

```sh
for d in patches/gcc-15.*; do echo "$d: $(ls $d | wc -l) files"; done
diff <(ls patches/gcc-15.2.0) <(ls patches/gcc-15.3.0)
```

## 6. Component notes

### 6.1 Verifying an archive

The sha1 in a hash file proves that later downloads are the file you saw. It does not prove that the file is the release. Check that once, when adding a version:

- GNU projects sign their tarballs. Fetch `<archive>.sig` from the same directory and run `gpg --verify` after importing the signer's key from a keyserver. gcc.gnu.org and kernel.org also publish checksum files (`sha512.sum`, `sha256sums.asc`), and GitHub shows a digest for every release asset.
- NetBSD publishes `SHA512` next to the sets; the lines have the form `SHA512 (base.tar.xz) = <hash>`. Compare all twelve files.
- isl publishes no signatures. Compare the `.tar.bz2` and the `.tar.xz` of the same version: both must unpack to identical trees.
- `https://ftpmirror.gnu.org` answers with a redirect. Use `curl -L`.
- If a mirror answers 404 for `gcc/<version>/<archive>`, another mirror or `gcc-<version>` as the directory name usually works.

### 6.2 Preparing a patch directory for a new version

Copy the directory of the nearest version and sort the files with `try` on a tree of the new version:

- `have`: the release contains the change. Delete the file.
- `ok`: the release does not have it. Keep the file and read it once to be sure it is still wanted (rule 2).
- `fail` or `fuzz`: read the code. If the release made the change in another form, delete the file. If only the context moved, port the hunks.

When a distribution has already moved to the same version, read its patch list first: the files it dropped are the ones the release contains, and the ones it regenerated are the ones whose context moved.

Keep the flavour suffixes: `-musl.diff` for musl-only changes, `-mingw.diff` for mingw-only changes, `-mingwhost.diff` for a change about a mingw host of a Canadian cross build.

### 6.3 GCC

A new GCC version gets the patch directory of the nearest version. What differs between versions:

- Two files are for the native and the Canadian builds, which compile GCC with an installed compiler; a cross build never exercises them. `0000-nostdinc.diff` gives `-nostdinc++` to the compiler of libstdc++ (section 8): 11.4.0, 11.5.0, 14.2.0 to 14.4.0, 15.2.0, 15.3.0 and 16.2.0 carry it, and a new version starts with the file of the release before. `0007-abort.diff` comments the `abort()` macro out of `gcc/system.h` for a mingw host: 11.4.0 and 11.5.0 carry it, and GCC 13 has the upstream change, so later versions need none.
- GCC 16 and later: the libc configure gets `-fno-link-libatomic` (`LIBC_CC_FOR_BUILD`), because GCC 16 links libatomic into every link before libatomic exists.
- GCC 11.2 to 13.2, 14.2, 14.3 and 15.1 to 15.2 need `libcody-Make-it-buildable-by-C++11-to-C++26.diff` on a host compiler whose default C++ dialect is C++20 or newer, as GCC 16. The fix is upstream's (2025-11-21) and is in 13.5.0, 14.4 and in the releases from 15.3 on; the 11 and 12 branches had been closed before, and GCC 10 and older have no `libcody`. The three libcody files are the same in 11.2.0 to 12.5.0, 13.2.0, 14.2.0, 14.3.0, 15.1.0 and 15.2.0, so one patch serves the eleven directories.
- GCC 11.2 to 13.2 and 14.2 to 14.3 need the fixes of the include order in `gcc/system.h` with a current libstdc++ on the host, as GCC 16: `build-Include-safe-ctype.h-after-C++-standard-headers.diff` for 11.2 to 13.2, `build-Move-sstream-and-memory-include-above-safe-ctype.h.diff` for 12.2 to 14.3, and `build-Move-memory-include-above-safe-ctype.h.diff` for 11.2 to 11.5. `safe-ctype.h` defines `toupper` and `tolower` as macros, which breaks the declarations that `<memory>` pulls in from `<locale_facets.h>`, so the C++ headers have to come first. Both changes are upstream's and in GCC 15, and 11.5.0, 12.5.0 and 13.5.0 have the first; the other files are ports. The one for 12.2.0 leaves out the `<sstream>` part, which GCC 12 has not. GCC 11 has no `INCLUDE_MEMORY`: `<memory>` comes through `unique-ptr.h` and through `libcody/cody.hh`, so the port includes it under `INCLUDE_MEMORY` and adds that define to the three files of the C++ front end that reach `cody.hh`, as GCC 12 does. The files of 11.4.0 and 11.5.0 expect the `#include <pthread.h>` that the mapper calloc patch puts there, which 11.2.0 and 11.3.0 have not. GCC 10 and older include no `<memory>` there.
- mingw targets: `--enable-tls` only for x86 with GCC 14.3 and later (`TLS_CONFIG`); the other mingw targets use the emulated TLS of libgcc.
- aarch64-w64-mingw32: GCC 16.2.0 is the first version with a 64-bit `long double`. No released GCC has SEH for that target, so C++ exceptions and `std::thread` do not work there; the clang toolchain is the answer for C++ on Windows on ARM.
- GCC 16.2.0 carries `0033-aarch64-w64-mingw32-host-mingwhost.diff`, upstream commit 36fabc14e4a1 of the trunk (2026-11-26), which adds the host and build configuration for `aarch64-w64-mingw32`. `fixincludes/configure` lists only the i?86 and x86_64 mingw hosts among the hosts that fix with two processes, so the native build of `aarch64-w64-mingw32` stopped in `fixincl.c` at `sys/wait.h`, and `gcc/config.host` had no case for the host. The commit moves `x-mingw32` and `xm-mingw32.h` from `gcc/config/i386` to `gcc/config/mingw`; the file writes the two renames as a deletion and an addition, because the tree applies its patches with `patch(1)` (section 7.3). It has the suffix `-mingwhost.diff`: every change is for a mingw host or for the i386 and x86_64 mingw targets, and a Canadian cross build with an `aarch64-w64-mingw32` host needs it whatever the target is. The `Makefile` applies the patches with that suffix to a mingw target and to a build with a mingw host (section 6.11). The hunks are made for the tree of 16.2.0, which differs from the trunk in the lines around them. Drop the file when the tracker of the release branch carries the commit. The native build of the target needs a second change in `litecross/Makefile.gcc` (section 6.11).
- GCC 14.3, 14.4, 15.2 and 15.3 carry `0013-native-tls-mingw.diff`; 15.2 and 15.3 also `0017-mingw-fix-tls-fdata-sections-mingw.diff`.
- The SEH and CodeView fixes of MSYS2 are mingw-only: `0030-i386-keep-seh-for-sysv-abi-functions-mingw.diff` and `0032-fix-codeview-crashes-mingw.diff`.
- GCC 11.3 and 11.4 need a cast in libiberty for a current host compiler (`0008-libiberty-mach-o-set-32-cast.diff`).
- GCC 6.5 to 11.5 need the aarch64 Darwin host of upstream commit 834c8749ced (the same change without its header for 6.5.0), or `xgcc` does not link on an arm64 macOS host: the `…-darwin-aarch64-self-host-driver` patch for 6.5 to 10.5, `0006-apple-silicon.patch` for 11.2 to 11.5. GCC 12 has the change.
- GCC 10.3 needs the include and library directory of `--with-zstd` passed to the build (`0009-with-zstd-prefix.diff`), or `lto1` fails to link.
- On macOS hosts, GCC 9.2 and older need `-Wl,-undefined,dynamic_lookup` for the libcc1 plugin.
- GCC 6 needs an explicit `#include <isl/val.h>` in `gcc/graphite.h`.
- The oldest version known to build on a current host is 6.5.0, on musl. GCC 5 and older do not build against the current isl.
- The patch directories of 12.2.0 and 12.5.0 have an incomplete musl set.
- GCC 9.5.0, 10.5.0, 11.5.0, 12.5.0 and 13.5.0 are the last releases of their series, and the releases Debian packages for them. They got the patch directory of the release before, less what the release contains: 11.5.0 the libiberty cast and the first include order fix, 13.5.0 the three fixes for a current host, the i386 early-clobber fix of PR 110792 and the two LoongArch linker changes. Two files of 13.2.0 have no target in 13.5.0: `1008-DP-Use-push-state-pop-state-for-gold…`, because configure writes `libsanitizer.spec` with `--push-state` and `--pop-state` there, and the libgccjit file, which Alpine's later sets do not carry either.
- GCC 16.2.0 carries `PR128472-s390-libgcc-disable-decimal-float.diff`, upstream's fix for the libgcc build of s390x with `--disable-decimal-float`: the `_Float16` support of GCC 16 added conversions to and from decimal float, which fail without it. The fix is in trunk since 2026-11-05; drop the file when the release carries it.
- GCC 16.2.0 carries `0013-freebsd-libgcc-cpuinfo-hwcap.diff`: the CPU feature detection of libgcc for aarch64 calls `getauxval` under the guard of `<sys/auxv.h>`, which FreeBSD has without the function. The guard of `<asm/hwcap.h>`, which GCC 15 has and which the FreeBSD port restores for GCC 16 ([PR 294062](https://bugs.freebsd.org/bugzilla/show_bug.cgi?id=294062)), compiles the detection out there.
- GCC 6.5.0 to 16.2.0 carry `freebsd-netbsd-pie-startfiles.diff` under the next number of each directory (`0035-…` in 16.2.0), written here. The FreeBSD and NetBSD targets take position independent executables by default, as every ELF target (`PIE_CONFIG` in `litecross/Makefile.gcc`): the base system of FreeBSD has them since 13.1, and rustc links the executables of both systems as PIE, so C code that a build system compiles without `-fPIC` has to go into a PIE. The specs of GCC for these targets, `config/freebsd-spec.h` and `config/netbsd-elf.h`, take the shared start and end files for the option `-pie` alone, and GCC 6 to 8 take none for NetBSD at all. With `--enable-default-pie` the driver passes `-pie` to the linker without the option (`LINK_PIE_SPEC` of the driver), and the link still takes `crtbegin.o`, which is not position independent: every program stops with `crtbegin.o: relocation R_X86_64_32 against hidden symbol '__TMC_END__' can not be used when making a PIE object` (section 8). The patch makes the specs use `PIE_SPEC`, as `gnu-user.h` does in the tree of every one of these versions, and keeps a static link on `crt1.o`, `crtbeginT.o` and `crtend.o`. In GCC 8.5.0 and later `PIE_SPEC` is `!no-pie` where PIE is the default, and the specs name it as one case beside `shared`. In GCC 6.5.0 and 7.5.0 the patches of the directory bring the form before PR 81523 back (`Revert-PR-driver-81523-Make-static-override-pie.diff`, `static-pie-support.diff`): `PIE_SPEC` ends in `:;` and stands in a group of its own, `%{" PIE_SPEC ":Scrt1.o%s}`, with `%{" NO_PIE_SPEC ":…}` for the other links. Named beside `shared` there, the driver stops every link with `braced spec … is invalid at ':'` (section 8). For NetBSD in GCC 6 to 8 the patch brings the choice of `crtbeginS.o` and `crtendS.o` for PIE itself, the change of upstream r265994 (PR 87221) that GCC 9 has. The files have no target suffix: they change two headers that only these targets read. GCC 6.5.0 and 7.5.0 also carry `static-link-not-pie-freebsd.diff` and `static-link-not-pie-netbsd.diff`, the same hunk for FreeBSD alone and for NetBSD alone: the driver of these two versions links `-static` position independent, which needs `rcrt1.o` or `rcrt0.o`, and FreeBSD 14.5 and 15.2 and NetBSD 11.1 ship neither, so `static` goes back into `NO_PIE_SPEC` of `gcc.c` for the two systems: a static link stays on the files of a link that is not position independent, as in GCC 8 and later. Each file is made for the headers of its version, and a new GCC version needs one for its own. GCC 4.2.1 and 5.3.0 get no file: they do not build on a current host, and GCC 5 has no `--enable-default-pie`. Upstream has the same specs in the trunk and in the release branches as of 2026-12-25; drop the files when a release carries the change.
- GCC 15.1 to 15.3 and 16.2.0 carry `build-Parenthesize-libiberty-redeclarations.diff`, the hunk of upstream commit 871ec62eab32 for `ffs`, `mkstemps` and `memrchr` (PR bootstrap/127914), for FreeBSD 15.2 and later. The `<string.h>` of FreeBSD 15.2 defines the functions that keep the qualifiers of their pointer argument as macros over `_Generic`, `memrchr` among them, and libiberty.h redeclares `memrchr` on every system that is neither glibc nor Linux; libstdc++ includes `<stdio.h>` before it in `cp-demangle.c`. GCC 14 and older have no such redeclaration. The other hunks of the commit touch redeclarations that `HAVE_DECL_*` guards. The file has no target suffix, although only FreeBSD needs the change: `lto-plugin.c` is a source of the host side and includes the system headers before libiberty.h, so a Canadian build with a FreeBSD 15.2 host needs it whatever the target is, and patches are chosen by the target (section 3.10). Drop the files when a release carries the commit.
- GCC 16.2.0 carries `PR127153-loongarch-both-nonzero-miscompile.diff`, a wrong-code fix from the GCC 16 branch that crosstool-NG and nixpkgs ship.
- GCC 6.5.0 to 16.2.0 carry `sparc-builtin-argument-lists-end-with-null-tree.diff` under the next number of each directory (`0034-…` in 16.2.0), written here: `gcc/config/sparc/sparc.c`, `sparc.cc` from 12 on, ends its 42 calls of `build_function_type_list` with the literal `0`, 33 in 6.5.0, which the function reads as a `tree`, and cc1 of the sparc target reads the upper half of the slot as part of the next argument type on an arm64 macOS host, which passes the variadic arguments on the stack (section 8). What is there is what an earlier call left: in the builds of 15.3.0 and 16.2.0 it is not zero and cc1 dies at its first run; in the one of 6.5.0 it was zero, and cc1 ran. The read is undefined in every release. The patch ends the calls with `NULL_TREE`, as the other backends do, and is made for the file of each version. The file has no target suffix: the fault depends on the host, and every kind of sparc target needs the change. Upstream has no fix as of 2026-12-24: the trunk has the same code, and `bpf.cc` and `pa.cc` have the same calls; no target of the tree uses these backends. GCC 4.2.1 and 5.3.0 get no file: they do not build on a current host. Drop the files when a release carries the change.
- GCC 15.1 to 15.3 carry `PR126426-ext-dce-vector-mode-uses.diff` and `PR127367-ext-dce-multi-reg-hard-regs.diff`, two wrong-code fixes of the ext-dce pass that are on their release branches and that OpenWrt ships for GCC 15. The file for 15.1.0 has its include hunk made for a tree without `#include "target.h"`. GCC 14 has no ext-dce pass. A release that contains the commits (15.4) does not get the files. 16.2.0 has the commits in its tracker (section 3.3), together with the arm NEON misalignment fix of PR 124342 that OpenEmbedded ships for 16.2.0.
- GCC 7.5.0 to 16.2.0 carry `CVE-2026-95619.diff` (aligned new does not detect a size overflow, CVSS 7.7) and GCC 6.5.0 to 16.2.0 `CVE-2026-102010.diff` (use-after-free in a pbds binary heap, 7.0). For 13.2.0 and older they are backports of the upstream commits: the aligned new fix is adapted to the `new_opa.cc` of 7.5 to 13.2, which has no memalign path and, in 7 and 8, rounds with a remainder; 12.5.0 and 13.5.0 have the `new_opa.cc` of GCC 14 and take the fix of the gcc-14 branch unchanged. Only the mingw targets reach the overflow, through `_aligned_malloc` under Wine. The wrap test of the fix fails on 10.3.0 and 10.5.0 with the optimizing options, one count per size, although the library is right: their `-fallocation-dce`, on from `-O1` on, removes the call of the throwing form whose result is unused and runs the rest of the `try` block. Check them with `-O0` or `-fno-allocation-dce`.
- GCC 14 to 16 carry the further libstdc++ fixes that Debian, Fedora and OpenEmbedded ship for the same versions. Debian also has PR 118099, PR 127666, CVE-2026-114690, CVE-2026-114691 and CVE-2026-115455 for gcc 11 to 13; they score below 7.0 and are left out there.
- GCC 16.2.0 carries `libstdc-weak-pthread-cond-clockwait.diff`. Since GCC 16 the wait of `std::atomic` for a target without Linux futex is in `src/c++20/atomic.cc`, and riscv32 is the only Linux target without one: its kernel headers have `futex_time64` and no `SYS_futex`. The code calls `pthread_cond_clockwait` through an inline of `<bits/std_mutex.h>`, a strong reference in `libstdc++.so`. glibc before 2.34 keeps the function in libpthread, which `libstdc++.so` does not need, so no C++ program of `riscv32-linux-gnu` links without `-pthread`, and the C++ smoke test of `riscv32-linux-gnu` and `riscv32-linux-gnu-2.33` fails (section 8). GCC 15 has the fallback as templates in `<bits/atomic_wait.h>` only, and its libraries link. The patch makes the reference weak with the `__gthrw` macro of `<bits/gthr.h>`, as the other pthread functions are, and skips the call where no thread library is linked. A target with futex does not compile the call, and with glibc 2.34 and later the function is in libc. Upstream has no fix as of 2026-12-18: trunk has the same code. Drop the file when a release carries one. A statically linked program of such a target that waits on an atomic has to link libpthread whole since then (`-Wl,--whole-archive -lpthread -Wl,--no-whole-archive`): the linker takes no member of an archive for a weak reference, and libstdc++ is compiled once, with `-fPIC`, for both of its libraries. Before the patch such a program ran and crashed when it exited, as one that uses `std::condition_variable` does, because `pthread_cond_destroy` is not linked either.

### 6.4 glibc

`x86_64-linux-gnu` is pinned to glibc 2.28 in `targets.yaml`, so the default target does not test the default glibc; name a `-<version>` ID for that. The libc is configured with `--enable-kernel=3.2.0 --disable-nscd --disable-crypt`.

A new version: section 3.6. Keep `i386-fix-rtld_hidden_def-without-HAVE_GCC_IFUNC.diff` on every version from 2.38 on.

glibc 2.17 and 2.27 to 2.33 carry `z-CVE-2026-136270-intl-output-charset-at-secure.patch`, `z-CVE-2026-146837-catgets-catopen-path-traversal.patch` and `z-CVE-2026-146838-localedata-cp1255-mb-cur-max.patch`, backports of three fixes that the frozen branches of 2.27 to 2.33 have not taken, in a tree that has no release branch for 2.17. The same directories keep the other backports of the earlier audits, among them CVE-2026-4046, CVE-2026-5435, CVE-2026-5450, CVE-2026-5928, CVE-2026-6238 and CVE-2026-84243.

The release branches from 2.34 on take their fixes in batches. Between 2026-12-14 and 2026-12-16 each of them took the eight CVE fixes of the paragraph above and CVE-2026-145112 (35 commits on 2.34 to 2.40, 9 to 11 on 2.41 to 2.44); the branches of 2.37 to 2.40 took CVE-2026-19499 as well. Between 2026-12-18 and 2026-12-29 they took CVE-2026-146837 (catgets, from 2.41 on), the seventh argument of the cancellable syscalls (bug 35251, from 2.41 on), the guard markers of a `PROT_NONE` fallback (bug 35170, from 2.42 on), the joinstate after a failed `pthread_create` and fork (bug 35075, from 2.43 on), the whole-directory `fts_children` without a comparison function and the fts aliases of mips64 n64 (2.44), and the zero fill of `siginfo_t` with its test (2.36 to 2.40). The branches of 2.34 and 2.35 have stood still since 2026-12-17. A tracker that carries a fix makes its standalone backport redundant: after a refresh, apply-test every `z-CVE-*` file of the directory on the tree that carries the tracker. One that reverses is carried. One that fails on a hunk can be carried too, when the branch took a later form of the fix (2.35 did for CVE-2026-4046): build the tree with and without the file and compare the files it touches. On 2026-12-18 the standalone files of 2.34 to 2.40 were deleted that way.

CVEs that stay open on 2.17 and 2.27 to 2.33 on purpose, with the score of NVD: CVE-2026-145112 (double free in `re_copy_regs` after an allocation failure, 3.7), CVE-2026-100290 (double free in `regcomp` and `regexec` after an allocation failure, 3.7), CVE-2026-115819 (one byte past the end of a buffer in the wide `scanf` with `%s`, 4.8), and CVE-2026-121757, CVE-2026-121758 and CVE-2026-124024 (reads past the input of iconv converters, 5.9 each). The branches from 2.34 on have them through their trackers. CVE-2026-148716 (3.1) needs `RES_NOAAAA`, which exists from 2.36 on. CVE-2026-146837 (path traversal through the `LANG` entries that `catopen` reads, 7.0) had no fix until 2026-12-18. The branches of 2.41 to 2.44 took it; upstream did not backport it below 2.41, so the trackers of 2.34 to 2.40 do not have it either, and 2.17 and 2.27 to 2.40 carry the standalone backport since the audit of 2026-12-30.

glibc 2.17 carries `z-make-syscalls-posix-shell.patch`, the code parts of three upstream commits (0a834ddecbb0, d9efd775ba51 and 95b07fbcc702) that make `sysdeps/unix/make-syscalls.sh` and the rule for `stub-syscalls.c` in `sysdeps/unix/Makefile` portable to POSIX shells. In 2.17 only the syscall table of the x32 ABI takes the path they change, with the two vDSO calls `gettimeofday` and `time`. The script wrote the rule with `echo` and a backslash-n in the text, which the `echo` of the `/bin/sh` of macOS turns into a newline, so the headers of `x86_64-linux-gnux32-2.17` did not install on a macOS host (section 8); and it used the `${parameter/pattern/string}` expansion of bash, which dash rejects. The versions from 2.27 on have the changes. 2.17 has no release branch: drop the file when the aggregate carries the commits, which section 3.9 reports.

### 6.5 binutils

Move to a new release when there is one, and complete a series when its last release is missing: 2.46.1 is the last release of the 2.46 series and carries the directory of 2.46.0 unchanged. The old versions keep the fixes that Debian and crosstool-NG still carry for them. `1004-ld-pdb-read-inline-lines-signature-mingw.diff` of 2.44 to 2.47 repaired a link that aborted with `-gcodeview`. `patches/binutils-2.47/git-updates.patch` carries the fixes of the release branch; the tools report `2.47.0.<date>`. CVE-2026-140038 (gprofng creates predictable temporary directories, 5.1) does not reach anything the tree ships: `BINUTILS_CONFIG` disables gprofng.

binutils 2.45 to 2.47 carry `1005-Parenthesize-libiberty-redeclarations.diff`. The `<string.h>` of FreeBSD 15.2 defines `memrchr` and the other functions that keep the qualifiers of their pointer argument as macros over `_Generic` in C23 (section 6.9), and the `include/libiberty.h` of binutils redeclares `memrchr` on every system that is neither glibc nor Linux. bfd compiles that header after `<stdio.h>` and does not define `HAVE_MEMRCHR`, so a native build for a FreeBSD 15.2 host stops in bfd with `expected identifier or '(' before '_Generic'`. The redeclarations of `memrchr` and `mkstemps` came into the header with 2.45: 2.44 and older have only the one of `ffs`, which a `HAVE_DECL_FFS` guard skips where the system declares the function, so they need no file. The file is the hunk of GCC's commit 871ec62eab32 for `ffs`, `mkstemps` and `memrchr` (PR bootstrap/127914), the one that GCC 15.1 to 15.3 and 16.2.0 carry as `build-Parenthesize-libiberty-redeclarations.diff` (section 6.3), made for the copy of binutils: as of 2026-12-24 the master branch of binutils has the same header without the change. Only a native build for FreeBSD 15.2 and later reaches it, and since patches are chosen by the target and not by the host, it has no suffix. Drop the file when a release carries the change.

### 6.6 gmp, mpfr, mpc, isl

They are built inside every GCC (section 7.4), so a bump changes all toolchains. Build the newest and the oldest GCC version that is meant to work.

### 6.7 musl

Hash file, defaults, and the patch directory of the previous version minus what the release contains.

The i386 targets (`i486`, `i586`, `i686`) build without the default stack protector (`SSP_CONFIG` in `litecross/Makefile.gcc`). Their PIE code calls `__stack_chk_fail_local`, which musl has in `libc.a` only; GCC adds `libssp_nonshared`, which has it, only for an explicit `-fstack-protector` option (`0001-ssp_nonshared-musl.diff`, the patch of OpenEmbedded). With the default on, libatomic fails to configure and no program links. `-fstack-protector-strong` on the command line works. GCC has no fix of its own: [PR127138](https://gcc.gnu.org/bugzilla/show_bug.cgi?id=127138).

### 6.8 NetBSD

A bump touches the hash files of all twelve sets, `NETBSD_VER` in the Makefile, and the `NETBSD_VER` line of every NetBSD target in `targets.yaml`. The sets of a release are listed under `https://ftp.netbsd.org/pub/NetBSD/NetBSD-<version>/<arch>/binary/sets/`, with a `SHA512` file. The archive format is a property of the architecture and changes between releases (section 7.5): amd64 and evbarm-aarch64 ship `tar.xz`, i386, evbppc and evbmips-mipsel ship `tgz`, and sparc64 switched from `tar.xz` to `tgz` with NetBSD 11. Releases disappear from the mirrors, the archive included: 10.1 was gone from all of them within a year.

Position independent executables are the default, as for every ELF target; the compiler takes the start files for them through its spec (section 6.3).

### 6.9 FreeBSD

`freebsd-<version>-<arch>.tar.xz` for amd64, aarch64, powerpc, powerpc64, powerpc64le and riscv64. Pruned releases are still on `archive.freebsd.org`, and the download rule tries it second. Target names keep their old numbers when they move: `freebsd13` and `freebsd14` both build 14.5, `freebsd15` builds 15.2. The hash files of a release stay when its targets move on. The `MANIFEST` of the release directory carries the SHA256 of every set. From 15.2 on, the headers define the functions that keep the qualifiers of their pointer argument as macros over `_Generic` (`memchr`, `memcpy`, `memrchr`, `strchr` and the others), in C only; a program or a library that declares one of them itself needs the name in parentheses, as GCC does (section 6.3).

Position independent executables are the default, as for every ELF target; `Scrt1.o` of the base set is the start file (section 6.3).

The `libc++.so` of the base set is a linker script that names `/lib/libc++.so.1` and `/usr/lib/libcxxrt.so`; the sysroot keeps both in `lib/`, so `FREEBSD_FIX_SYMLINKS` writes the script over with the names of its directory. The cc crate links C++ code of the FreeBSD targets against libc++ whatever the compiler is.

### 6.10 Linux

`LINUX_VER` names a kernel release whose headers are installed. The patch directory is `patches/linux-<version>/`.

A pass moves the default series. The other series the tree carries, from 4.19 to 6.15, stay at their versions: no target pins `LINUX_VER`, a user picks them through the environment for their own reasons, and each would need its own hash file, patch directory and build to move.

### 6.11 mingw-w64

`MINGW_CONFIG` is `--with-default-msvcrt=ucrt --with-default-win32-winnt=0x601`, the same choice as llvm-mingw. `--enable-secure-api` is recognised by nothing, `--with-default-win32-winnt` by the headers only, and `--with-default-msvcrt` by the headers and the CRT.

The printf family of the UCRT prints `long double` as `double`. `-D__USE_MINGW_ANSI_STDIO=1` selects the printf of mingw-w64, which keeps the type. libstdc++ prints `long double` correctly without the macro. The libc++ of the clang toolchain formats floating point through the printf family and is therefore built with the macro (section 6.12).

`litecross/Makefile.gcc` gives the CRT and the winpthreads of an `aarch64` mingw target `-mno-outline-atomics`. winpthreads links its DLL before libgcc exists, where the helpers of the outline atomics of aarch64 live, so a build without the flag stops at `undefined reference to __aarch64_ldadd4_sync`. Cross and Canadian builds always passed the flag. The native build of `aarch64-w64-mingw32` did not, and stopped there, until 2026-12-24: a native build takes the compiler and the tools from the environment, and the flags are set for it separately now.

### 6.12 LLVM

It belongs to the clang toolchain (`build.sh -e clang`, `sources.sh -T clang`). The patch directory is `patches/llvm-project-<version>.src/`; a new version gets a copy of the previous one, and the old directory stays. `1004-clangcodegen-depend-on-analysis_gen.patch` covers a missing CMake dependency whose upstream fix is on main only; the build also pre-materialises `ninja intrinsics_gen analysis_gen`.

`FULL_LLVM_CONFIG` builds libc++ for the i586, i686 and x86_64 mingw targets with `LIBCXX_ADDITIONAL_COMPILE_FLAGS=-D__USE_MINGW_ANSI_STDIO=1`, as `build-libcxx.sh` of llvm-mingw does: the printf family of the UCRT prints `long double` as `double` (section 6.11). `RUNTIMES_<target>_<name>` hands `<name>` to the runtimes build as a CMake cache variable; `LIBCXX_CXX_FLAGS` is only a name in a comment of `libcxx/CMakeLists.txt`.

### 6.13 zlib, zstd, libxml2

They are built as host dependencies of the clang toolchain; zstd is also used by GCC. `ZLIB_SITE` is the GitHub release page, because `zlib.net` dropped the old tarballs, and the download rule reads the version from the archive name. The CMake of libxml2 prints `2.9.13` during the build; that is a fallback string.

CVE-2026-137067 (use after free in `xmlValidatePopElement`, over `llvm-mt` 2.15.4 is affected and no release carries the fix) stays open until a release does: the merge of `llvm-mt` reads the manifest and writes it out, and never calls the validation API the bug is in. Revisit when 2.15.5 is out.

The `configure` of libxml2 stops with `pkg-config not found` when the host has none, whatever the options of zlib say; the check is unconditional in 2.15. The containers of `single-target.yml` install `pkgconf` for the clang build, and the macOS runners carry it in their image.

libxml2 is there for `llvm-mt` alone and is built without zlib: LLVM links the archive into `LLVMWindowsManifest` as it is, with zlib that link would want the symbols of zlib, and the link test of the configure of LLVM, which links the archive alone, would fail on them. That failure is what `0100-libxml2-config.patch` skipped, a patch of the set the LLVM part came with: it answered the test with `ON`, the value went into `llvm/Config/config.h` as `#define LLVM_ENABLE_LIBXML2 ON`, and the preprocessor reads `ON` as 0. So `llvm-mt` was built without its code of libxml2 in the packages up to v0.8.2 and answered `no libxml2` to every manifest. The patch is gone from the set of 23.1.8: the test of upstream runs, and with `LLVM_ENABLE_LIBXML2=FORCE_ON` an archive it cannot link stops the build. The directories of the earlier versions keep their copy; they are not built. The smoke of the clang toolchain merges a manifest.

`lld-link` gives the manifests of `/MANIFESTINPUT` to `mt.exe`, the name of the tool of the Windows SDK, and looks for that name alone in the PATH (llvm/llvm-project #119318): `bin/mt.exe` is a link to `llvm-mt`, and the smoke links an executable with a manifest in the input.

### 6.14 The macOS host

`scripts/build.sh` exports `MACOSX_DEPLOYMENT_TARGET` with a default of 11.0. Without it the host compiler's default wins, and that follows the machine: a clang built on a current macOS had `minos 27.0`. Such a binary still starts on older releases, but the symbols it linked from the newer SDK may be missing there.

## 7. Background: where things live and how the build uses them

### 7.1 Where things live

| What | Where | Remarks |
|---|---|---|
| Default versions for a plain `make` | top of `Makefile` | used only when `build.sh` is not involved |
| Default versions for `build.sh` and CI | `defaults:` block of `scripts/targets.yaml` | |
| Versions of a single target | entries of `scripts/targets.yaml` | `x86_64-linux-gnu` builds glibc 2.28; no target pins `GCC_VER` |
| Target list | `scripts/targets.yaml` | one entry per `TARGET`, plus entries with an `ID` such as `x86_64-linux-gnu-2.43` |
| Downloadable archives | `hashes/<archive>.sha1` | one line `<sha1>  <archive>` |
| Download sites | `*_SITE` in `Makefile` | `CHINA=1` switches to mirrors in China |
| Patches | `patches/<component>-<version>/` | one directory per carried version |
| Build driver | `scripts/build.sh` | writes `config.mak`, calls make |
| Source list and cache key | `scripts/sources.sh` | `list`, `download`, `cache-key` |
| GCC and binutils build | `litecross/Makefile.gcc` | |
| Clang toolchain build | `litecross/Makefile.clang` | |
| The compiler of a macOS host made of the tools of Xcode | `scripts/darwin-host-wrappers.sh` | a Canadian build with a macOS host, the clang package of `darwin-x86_64` |
| Symlink-safe wrapper around `patch` | `cowpatch.sh` | for the kernel sources |
| Build, test and release of one target | `.github/workflows/single-target.yml` | |
| The target list of a stage and batches of it; starting every batch of a stage at once | `scripts/ci-dispatch.sh`, `multi-target.yml`, `native-multi.yml`, `canadian-cross-multi.yml` | |
| Running the batches and stages of a release one after the other | `scripts/ci-chain.sh` | `stages`, `start`, `next` |
| Skipping a target that the release has already, or building it again | `scripts/ci-released.sh`, `.github/actions/check-release` | the input `force` |
| The release that holds the asset of a target, and the notes of a release | `scripts/release-name.sh`, `scripts/generate-release-notes.sh` | |

`CONFIG_SUB_REV` lives in the Makefile and again as a fixed value in `scripts/build.sh`.

### 7.2 Download and extraction

The Makefile has one generic download rule, `$(SOURCES)/%: hashes/%.sha1`. The site comes from the prefix of the archive name. An archive can be downloaded if and only if it has a hash file. Downloads go through `curl -f` with retries and a limit of 600 seconds per request, and without resume; a large file on a slow mirror never finishes, so fetch it by hand and compare the sha1.

`scripts/sources.sh` turns the versions of `targets.yaml` into archive names and reads the extension of an archive from its hash file:

- `list [-T <id>|clang]` prints the archives a target needs.
- `download -S <dir> [-T <id>|clang] [-C]` fetches them; `-C` selects the mirrors in China.
- `cache-key [-T <id>|clang]` prints the key CI uses for its sources cache.

It reads only `targets.yaml`; a version given in the environment is downloaded by the Makefile rule at build time.

Extraction is chosen by extension: `.tar.gz`, `.tar.bz2` and `.tar.xz` have rules, `.tgz` only inside the NetBSD rules. The kernel sources are unpacked once and linked into the build directory as a tree of symlinks; `cowpatch.sh` copies each symlinked file that a patch touches. The BSD sets are not copied: the build directory is a symlink to the unpacked set.

### 7.3 Patch application

For every component, the Makefile extracts the archive, then applies all files of `patches/<component>-<version>/` in one run of `patch -p1`. The files are concatenated in the byte order of their names. The Makefile lists them with `ls` under `LC_ALL=C` for that: the sort of `$(wildcard)` follows the collation of the locale, and under the UTF-8 locale of a macOS runner the tracker came before the standalone files, whose changes its hunks expect.

| Target | Left out |
|---|---|
| mingw | `*-musl.diff`, `*-gnu.diff`, `*-freebsd.diff`, `*-netbsd.diff`, `*-nonmingw.diff` |
| freebsd | `*-mingw.diff`, `*-gnu.diff`, `*-musl.diff`, `*-netbsd.diff`, `*-nofreebsd.diff` |
| netbsd | `*-mingw.diff`, `*-gnu.diff`, `*-musl.diff`, `*-freebsd.diff`, `*-nonetbsd.diff` |
| musl | `*-mingw.diff`, `*-gnu.diff`, `*-freebsd.diff`, `*-netbsd.diff`, `*-nonmusl.diff` |
| anything else (glibc) | `*-mingw.diff`, `*-musl.diff`, `*-freebsd.diff`, `*-netbsd.diff`, `*-nongnu.diff` |

The filter matches these suffixes with the `.diff` extension; in practice only `-musl.diff` and `-mingw.diff` are in use. Every other file, whatever its extension, is applied everywhere. After patching, every `config.sub` and `config.guess` is replaced with the pinned copies.

What matters when something goes wrong:

- `patch` runs with its default fuzz of 2. Read the apply log for `with fuzz`, not only for `FAILED`.
- A hunk that does not apply makes `patch` exit with 1, and that is the exit status of the Makefile rule. The build stops.
- A file without a trailing newline glues itself to the next file, and a hunk header that announces more lines than the hunk has makes `patch` swallow the first lines of the next file.
- A dry run of the whole directory reports `No file to patch` for a file that an earlier patch of the same stream created. Apply for real.
- Renames need GNU patch 2.7 or later; Apple's `/usr/bin/patch` changes the old path and exits with 0.
- Keep the `---` and `+++` lines after a `diff --git` line. GNU patch finds the file without them; Apple's `patch` asks for the file name and skips the hunk.
- glibc 2.39 and later ship the directory `advisories/`, and their tracker adds a file named `ADVISORIES` next to it. On a case-insensitive filesystem the two collide and `patch` refuses.

### 7.4 GCC and its in-tree libraries

`litecross/Makefile.gcc` builds GCC and binutils in one configured tree and links the sources of gmp, mpfr, mpc and isl into it. Every GCC version is compiled against them, so a bump of one changes all toolchains. An in-tree isl turns graphite on; the isl API matters for every GCC from 6 on.

The host side of GCC (the driver, the compiler proper, `lto-plugin`, libiberty and the libraries linked into them) is compiled against the headers of the host; the target libraries (libgcc, libstdc++, libatomic and the rest) against those of the target. The host is the machine in a cross build, the target in a native build and the argument of `-H` in a Canadian build. In a Canadian build the target libraries are compiled by the cross toolchain of the machine, so the new compiler does not run during its own build.

`ar` needs the LTO plugin to read an LTO object. The configure of GCC 14 and later gives the plugin to `ar` and `ranlib` when they know `--plugin`; for GCC 13 and older `litecross/Makefile.gcc` does the same in a native and a Canadian build, where the compiler of the host exists before the build (`HOST_AR_PLUGIN`).

The libc is built with the stage-one compiler, before libgcc, libatomic and libstdc++ exist. A flag that the libc build needs belongs in the compiler command of the libc configure, not in an exported `CFLAGS`: exported flags reach the prerequisites and break host tools such as zstd.

GCC also installs its own headers next to the compiler. For `<limits.h>` it installs the copy that continues into the `limits.h` of the system when the build sysroot has one at the time `all-gcc` runs, and the standalone copy otherwise. The libc is built after the compiler, so the standalone copy is what comes out, and the search order of a glibc target reaches it before the headers of the libc: no `PATH_MAX`, `MB_LEN_MAX` 1, `_FORTIFY_SOURCE` failing on glibc 2.17, and binutils compiled by such a toolchain for a Linux host failing on `PATH_MAX` in `ldmain.c`. `obj_gcc/gcc/.lc_headers` makes the headers again once the headers of the libc are in the sysroot, before libgcc; the rule of GCC then takes the copy that continues. The mingw targets need no second pass: their headers are in the sysroot before `all-gcc`. Having the other copy from the start (`LIMITS_H_TEST=true`) is not an option: glibc 2.17 is configured with the stage-one compiler, and the preprocessor check of its configure includes `<limits.h>`, which the copy that continues cannot resolve while the libc headers do not exist. musl is not affected by the standalone copy: its search order lists the libc first.

### 7.5 Sysroots

glibc, musl and mingw-w64 are built from source. The BSD targets use the system libraries and headers of a release: the `base` set for FreeBSD, the `base` and `comp` sets for NetBSD. `FREEBSD_ARCH_RULES` maps a target to the directory of the FreeBSD download site.

### 7.6 CI

`single-target.yml` builds, tests and releases one target; the clang chain uses it for every run. A release runs in stages of batches, one batch at a time. The `build-on-*.yml` workflows start the first batch of `multi-target.yml`; the last job of a batch starts the next one when every target has ended (`scripts/ci-chain.sh`). A batch holds at most 35 targets, taken from the start of the list of the stage after those the chain leaves alone: the targets that are still missing are among them, with as many of the ones still waiting as the batch holds. The last batch starts the first batch of the next stage: the Canadian builds of the hosts in `canadian-cross-multi.yml`, one host after the other, and the native build in `native-multi.yml` last. The hosts of a platform are the `DEFAULT_HOSTS` of its starter workflow, `ci-chain.sh stages` reads them from there, and the native build follows on Linux alone. `native.yml` and `canadian-cross.yml` start a stage by hand. The input `batch-size` of a starter sets the size of the batches of the chain, 35 by default and 10 on `darwin-aarch64`: five macOS jobs run at once, and a job that waits one to three hours for a runner is cancelled, so a batch of 35 kept 6 to 10 of its jobs waiting for the next batch. The size goes along to the stages that follow. A batch run calls `single-target.yml` for each of its targets, about 35, which keeps it far from the 256 jobs a run may have. The full matrix of about 620 target IDs is built only there. The last two download the cross toolchains that the release has just published (`<target>-cross.tgz`, `<host>-cross.tgz`), put them first in `PATH` and build the default GCC version of the tree with `-K`; a macOS host brings its compiler along (below).

The toolchains of a version are spread over releases, so that none of them holds hundreds of assets. `scripts/release-name.sh` names the release of a target after the system it names: `glibc` alone for a toolchain without a glibc version, which takes the default one, and otherwise the part of its name that follows the architecture:

| Release | Holds |
|---------|-------|
| `<version>` | the clang packages, and the notes of the whole tree with an index of the releases below |
| `<version>-<platform>-glibc` | the toolchains without a glibc version, such as `aarch64-linux-gnu`, which take the default glibc |
| `<version>-<platform>-glibc-<version>` | the toolchains for a glibc version, such as `aarch64-linux-gnu-2.31` |
| `<version>-<platform>-musl`, `-mingw`, `-freebsd`, `-netbsd` | the toolchains for that system |

The platforms are the two built directly, `linux-aarch64` and `darwin-aarch64`, and the release platforms of the Canadian hosts, such as `windows-x86_64` and `darwin-x86_64`. A native build runs on the target itself and has no platform: `<version>-native` with the same suffixes. A platform has 24 releases of 4 to 31 assets. The notes of such a release list the targets in it alone: `scripts/generate-release-notes.sh` takes the release tag. A release job writes the notes of its own release only, so they never depend on which job ran last.

Linux jobs run `build.sh -LDPl -a -S ... -R ... -o ... -T <id>` inside an Alpine container; macOS jobs add `-c gcc-16 -x g++-16`. `-L`, `-D` and `-P` only shape the log, and `-a` creates the release archive.

`darwin-x86_64` has no runner of its own: it is a release platform whose toolchains the `darwin-aarch64` chain cross-compiles as a Canadian build with the host `x86_64-apple-darwin`, the stage its starter names in `DEFAULT_HOSTS`. The clang of Xcode builds for either architecture of macOS itself (`-arch`), so `scripts/darwin-host-wrappers.sh` makes `<host>-gcc`, `<host>-g++`, `<host>-ld`, `<host>-as` and the binutils of macOS under the name of the host out of it. `build.sh` calls it for a macOS host when it finds no cross compiler of that name, and the Canadian build runs on the arm64 runner with `-c gcc-16 -x g++-16` for its build tools; nothing of the host executes. Two details of the wrappers matter: the C++ dialect is that of GCC (`-std=gnu++20`), because the clang of Xcode defaults to C++14 and the isl tests of the GCC tree need C++17, and `-print-multi-os-directory` answers `.` like a GCC without multilibs, which the configure of libstdc++ and the install of libiberty ask for. `build.sh` then checks that every Mach-O file of the dist is of the architecture of the host. The clang package of the platform, `clang-darwin-x86_64.tgz`, is a universal build of the regular flow: the wrappers for `universal-apple-darwin` build zlib, zstd, libxml2 and the kernel headers for both architectures, `CMAKE_OSX_ARCHITECTURES=arm64;x86_64` in the environment makes `build.sh` pass the same to LLVM, and the clang it builds runs on the machine during the build and on both architectures afterwards.

What the workflows require:

- The sources cache key is `sources-<key>-<target>`. The namespace is shared by all workflows, and a per-target source set saved under the key without the target suffix was restored by every other job.
- A dispatch with `target=clang` ran in GCC mode until the workflow passed `-e clang` itself.
- macOS jobs create case-sensitive volumes for the work and source directories and install the toolchain onto that volume: eight headers of the Linux kernel differ in case only, and the workspace volume merges them. Only the archive goes back to the workspace, and the step that makes the volumes checks that the directory of the output tells the two cases apart.
- Workflows that start other workflows need `permissions: actions: write`, and uploads need `contents: write`.
- A step output reaches the jobs that follow only when its job declares it under `outputs:`; one the job does not declare arrives empty, without an error. The clang package of `darwin-x86_64` was built for arm64 alone that way on 2026-12-21: the build got no architecture, and it took a universal build of one and a half hours to show. `build.sh` stops at once now when the compiler of a clang build is the one for both architectures of macOS and no architecture is named.
- A workflow can be started with `gh workflow run` only when its file is on the default branch of the repository; the run then takes the file from the ref it is started at.
- A batch run waits in the concurrency group of its workflow: one run at a time per platform, host and ref. `queue: max` keeps up to 100 runs waiting and drops what comes beyond. A chain has one run at a time by itself; the group lines up only what is started again by hand, and `scripts/ci-dispatch.sh dispatch`, which starts every batch of a stage at once, refuses to take a group past 100.
- `ci-chain.sh next` runs in the last job of a batch and starts what follows. The next batch takes the targets that are still missing first, with as many of the ones still waiting as it holds. A target whose job got no runner, did not start, or whose release failed is in the next batch as long as it has had fewer runs than the limit of the platform: at most two further runs, ten for `darwin-*`, where the macOS runners are scarce. A target whose build failed in a step, ran out of the six hours of a job, or is at its limit is left alone for the rest of the stage and named in the summary of the job; the chain goes on. A run carries what is left alone in its input `skip` and the further runs each missing target has had in `retries`; every stage begins with both empty. A batch that was cancelled hands over to nothing.
- The setup job of a target checks the release before anything is built (`scripts/ci-released.sh`, through `.github/actions/check-release`). The asset is `<target>-cross.tgz` or `.zip`, `<target>-native*` for a native build, `clang-<platform>*` for clang, the package of the platform alone (`clang-win-x86_64`, `clang-win-aarch64` for Windows), each in the release that holds the target (the next paragraph); an asset split into parts counts by them. Until 2026-12-21 the prefix of clang was `clang-` for every platform, so one package counted for all of them. What is there is not built again, whatever started the run: a pushed tag, a chain, a batch by hand. A release is completed or repeated by starting it again, and an asset to be replaced is deleted first or built with `force`. The input `force` of every starter and batch workflow builds and releases what is there too; the upload replaces the asset. A chain passes the flag on to its stages.
- `ci-dispatch.sh dispatch` starts every batch of a stage once. A run of the batch that is queued or running is left alone, a successful one counts as done, and a failed one gets its failed jobs re-run, so it can be run again. A workflow that cannot be started is tried a few times, about 20 seconds apart: the API answers a secondary rate limit with a minute to wait. `ci-chain.sh start` and `next` leave out the targets whose asset is in the release of the tag, reading the assets of every release once, so a chain that broke is continued by starting its starter again: the stages that have nothing left are passed over, whatever stage broke.
- Release assets are limited to 2 GiB each; `release.yml` splits larger files. The `debug-run-id` input of `single-target.yml` reuses the artifact of an earlier run instead of rebuilding.
- `darwin-x86_64` was not built from 2026-12-18 to 2026-12-21. On the Intel image Homebrew pours no bottle for a formula that was updated since it stopped building for x86_64: the dependency step built 23 formulae from source, `gcc@16` for one hour and 44 minutes, and ended after three hours in a `brew link` conflict of the `python@3.15` that `yq` pulls in. The Intel runners are announced to go away in 2027. `build-on-darwin-x86_64.yml` is gone and the platform is out of the choice lists of the build platforms; since 2026-12-21 it is a release platform of the `darwin-aarch64` chain (above). A tag pushed before 2026-12-18 carries the workflow; the runs it started at such a tag are cancelled by hand.
- The macOS runners work under a UTF-8 locale, the Linux containers under C. The Makefile lists a patch stream in byte order, whatever the locale (section 7.3).
- A run at a tag releases into the tag. A run started from a branch with `tag=<release tag>` does the same: `single-target.yml` and `multi-target.yml` since 2026-12-18, the native and Canadian workflows since 2026-12-19. That completes a release at an older commit after a fix. A batch started by hand has the form `gh workflow run multi-target.yml --ref main -f name="<platform> batch <n>" -f platform=<platform> -f tag=<tag> -f targets='<targets>'`, with a batch of `scripts/ci-dispatch.sh batches --size 35` or the targets named; without `batch` it starts nothing after it. Cancel the runs of that platform at the old commit first: both queue in their own concurrency group, and the old ones fail at the patch step.
- The jobs that only split, start a run, set up or upload run on `ubuntu-slim` since 2026-12-18: one vCPU, 5 GB, a hard limit of 15 minutes, and `sudo`, `gh`, `jq` and `yq` on board. Each takes under a minute and a half. `Prepare Sources` and the build jobs stay on the full image: the first uploads a 3.5 GB artifact, the others run for hours.

## 8. Troubleshooting

Each entry is a symptom, its cause, and what to do.

**`File ADVISORIES is not a regular file -- refusing to patch`.** The tree is on a case-insensitive filesystem. Move the work directory to a case-sensitive volume.

**A toolchain built on macOS holds `linux/netfilter/xt_MARK.h` with the definitions of `xt_mark.h` in it, and no `xt_mark.h`.** The output directory was on a case-insensitive volume, where the two files of each of the eight pairs of kernel headers that differ in case only become one. Jobs on Linux are not affected. Build with `-o` on a case-sensitive volume; the jobs install to `/Volumes/cross/dist` since 2026-12-21. The archives of `darwin-aarch64` released before hold one file of each pair. Unpacked on a case-insensitive volume, the two files of a complete pair merge again, whichever the archive holds, and either spelling opens that one file with GCC and with clang: the packages of before work there like the complete ones. On a case-sensitive volume the spelling that is missing does not.

**`SOURCES FAILED` right after the build starts.** A download failed; search the log for `curl:`. `musl.libc.org` times out now and then, and `curl --retry` does not retry on SSL errors. `git.savannah.gnu.org` refuses TLS connections from some networks. Download the file with retries into the sources directory, check the hash, and start again. The same message appears when two builds share an empty sources directory.

**A hash mismatch from a GNU mirror.** `ftpmirror.gnu.org` answers with a redirect. Fetch again with `curl -L`.

**404 for a GCC tarball or a NetBSD set.** Not every mirror has the `gcc/<version>/` directory; try another mirror or `https://ftp.gnu.org/gnu/gcc/gcc-<version>/`. The Makefile retries downloads, but not on 404. The NetBSD mirrors answer 404 to `curl` without a browser `User-Agent`. A BSD release can also be gone.

**A snapshot version cannot be downloaded.** Snapshots stay on their server for a few weeks. `hashes/binutils-397a64b3.tar.bz2.sha1` is such a leftover.

**`No rule to make target` for a `.orig` target in a dry run.** The rules are anchored at the absolute `ORIG_DIR`. Pass an absolute target path.

**`No file to patch` in a dry run of a patch directory.** A file that an earlier patch of the same stream creates. Apply for real.

**A renamed file was patched under its old name.** Apple's `patch` is not rename-aware. Use GNU patch.

**`cannot find -latomic_asneeded` while linking glibc, with GCC 16.** The libc is linked before libatomic exists. The flag belongs in the compiler command of the libc configure. Do not export it in `CFLAGS`: the host build of zstd then fails with `unrecognized command-line option`.

**The headers of `x86_64-linux-gnux32-2.17` do not install on a macOS host: `obj_glibc/sysd-syscalls:46: *** missing separator`.** With dash as `/bin/sh`, as on Debian and Ubuntu, the same step stops with `Bad substitution` in `make-syscalls.sh`. glibc 2.17 writes the rule of a vDSO call with `echo` and a backslash-n in the text, and the `/bin/sh` of macOS is bash 3.2, whose `echo` turns the two characters into a newline. The tree carries the fix as `z-make-syscalls-posix-shell.patch` since 2026-12-24 (section 6.4); a tree without it builds the target on a host whose `/bin/sh` is bash.

**`undefined reference to __aarch64_ldadd4_sync`, `__aarch64_cas4_sync` or `__aarch64_swp4_sync` while winpthreads links `libwinpthread-1.dll` for `aarch64-w64-mingw32`.** The compiler outlines the atomics, and the helpers are in libgcc, which the build has not made yet. The CRT and winpthreads of the target are configured with `-mno-outline-atomics` (section 6.11); a configure line of `obj_mingw_pthreads` without the flag means that the kind of build does not pass it.

**cc1 of `sparc64-unknown-netbsd` stops with `internal compiler error: Segmentation fault: 11` at its first run, `s-selftest-c`, on an arm64 macOS host.** `gcc/config/sparc/sparc.cc` ends its calls of `build_function_type_list` with the literal `0`, which the function reads as a `tree`. The host passes the variadic arguments on the stack, where the four bytes of the `int` leave the upper half of the slot as it was, so cc1 takes it for another argument type, and the hashing of the function type reads through it. The tree carries the fix since 2026-12-24 for every GCC version from 6.5.0 on, as `<number>-sparc-builtin-argument-lists-end-with-null-tree.diff` (section 6.3). Hosts that pass the arguments in registers do not reach the fault: the toolchains of the target for the Linux hosts built without the patch.

**`__thread` does not compile on a mingw target.** `--enable-tls` was passed to a GCC that has no native TLS for the target.

**`'isl_val_free' was not declared in this scope` (GCC 6).** The patch is `patches/gcc-6.5.0/0029-graphite-include-isl-val.diff`.

**`'isl_map_n_out' was not declared` (GCC 5 and older).** These versions do not build against the current isl.

**`Undefined symbols for architecture arm64` while linking `libcc1plugin.la` on macOS.** The tree carries `-Wl,-undefined,dynamic_lookup` for 6.5.0, 7.5.0, 8.5.0 and 9.2.0; GCC 9.3 and later pass it themselves.

**`passing argument 1 of 'set_32' from incompatible pointer type` in libiberty (GCC 11.3, 11.4).** The cast patch is `0008-libiberty-mach-o-set-32-cast.diff`.

**`fatal error: zstd.h`, or `ld: library 'zstd' not found` while linking `lto1` (GCC 10.3).** `0009-with-zstd-prefix.diff` passes the directories of `--with-zstd` through `ZSTD_CPPFLAGS` and `ZSTD_LDFLAGS`, as GCC 11 does.

**The wrong glibc is being tested.** `x86_64-linux-gnu` builds glibc 2.28. Use an ID with the version.

**A toolchain built on macOS fails on an older macOS release.** `vtool -show-build` shows a `minos` above the version of that machine. `MACOSX_DEPLOYMENT_TARGET` was not set.

**A standalone patch fails with `Reversed (or previously applied) detected` after a tracker or an aggregate was refreshed.** It carries the same change now. Delete the standalone file.

**The GCC tracker comes out unchanged although the branch moved.** With `GCC_GIT`, `scripts/update-gcc-patches.sh` reads the local branch `releases/gcc-<N>` of the clone, and a fetch that moves only the remote-tracking branch leaves it behind. Move the local branch to the fetched head (`git update-ref refs/heads/releases/gcc-<N> <head>`), run the script again and compare the number of commits it reports. The count and the head in the first comment line of the file tell which state a tracker is.

**`patch unexpectedly ends in middle of line`, or the first hunk of a patch fails while the rest applies.** Two files were glued together. The lint of section 3.10 finds both causes.

**A hunk applied `with fuzz`.** Compare the files with the baseline of section 3.10; one that is new is to be looked at.

**A build uses the old version after a bump.** The build directory keeps its `config.mak` and its `src_*` symlinks. Build in a fresh directory.

**macOS differences.** The Makefile needs `sha1sum` and GNU make; use GNU `patch` as `gpatch`. BSD `sed -i` takes an extension argument and BSD `grep` has no `-P`. `mktemp -d` without a template ignores `TMPDIR`; give it a template. Run text tools on patch files with `LC_ALL=C`. Patterns that start with `-` need `grep -e`.

**`-fsanitize=address` does not link, or `-static-pie` fails on 32-bit arm.** Known limits of the configuration: libsanitizer is not built, and the arm ports of glibc 2.35 to 2.42 have no static PIE.

**`'PATH_MAX' undeclared`, or `Assumed value of MB_LEN_MAX wrong` with `_FORTIFY_SOURCE`, on a glibc target.** The toolchain has the standalone `limits.h` of GCC installed (section 7.4); it was built before the headers of GCC were made again after the libc headers. The same toolchain fails on `PATH_MAX` in `ldmain.c` when it compiles binutils for a Linux host. Until it is rebuilt, `-isystem <sysroot>/usr/include` puts the headers of the libc first.

**`C preprocessor ... fails sanity check` while configuring glibc 2.17, with `fatal error: limits.h: No such file or directory` below.** The compiler has the `limits.h` of GCC that continues into the one of the system while the libc headers do not exist yet. The copy that continues belongs after the libc headers (`obj_gcc/gcc/.lc_headers`, section 7.4), not from `all-gcc` on.

**`no matching function for call to 'S2C(const char8_t [2])'` while building GCC 11.2 to 15.2.** The host compiler defaults to C++20 or newer. `libcody-Make-it-buildable-by-C++11-to-C++26.diff` belongs in the patch directory (section 6.3).

**`Undefined symbols for architecture arm64: "_host_hooks"` while linking `xgcc` or `lto1`.** The version's patch directory has no aarch64 Darwin host. Up to GCC 11.5 it comes from a patch file (section 6.3); GCC 12 has it.

**`undefined reference to 'pthread_cond_clockwait'` from `libstdc++.so` while a C++ program of `riscv32-linux-gnu` or `riscv32-linux-gnu-2.33` is linked without `-pthread`, or the C++ smoke test of one of them fails with it.** `libstdc++.so` of GCC 16 holds a strong reference to the function for a target without futex, and glibc before 2.34 keeps it in libpthread. The patch is `patches/gcc-16.2.0/libstdc-weak-pthread-cond-clockwait.diff` (section 6.3); a toolchain built without it has to be rebuilt. A statically linked program of such a target that waits on an atomic links libpthread whole.

**Every build on a macOS host stops in the patch step, with `Hunk #1 FAILED` under a `patching file libstdc++-v3/include/std/bitset` line of the GCC tracker.** The host sorts file names by the collation of its locale, which puts the tracker before the standalone files of the same commits, and the hunks of the tracker expect their changes. The Makefile lists the stream in byte order since 2026-12-18 (section 7.3). A tag pushed before carries the old Makefile: start its batches again from a branch with `tag=<tag>` (section 7.6).

**`macro 'toupper' passed 2 arguments, but takes just 1` in `bits/locale_facets.h` while building GCC 11.2 to 14.3.** The libstdc++ of the host compiler reaches `<locale_facets.h>` through `<memory>`, as libstdc++ 16 does. The `build-…safe-ctype…diff` files of the version belong in the patch directory (section 6.3).

**`decimal floating-point not supported for this target` in `libgcc/config/s390/_dpd_hf_to_*.c` while building GCC 16 for s390x.** The build passes `--disable-decimal-float`. `PR128472-s390-libgcc-disable-decimal-float.diff` belongs in the patch directory (section 6.3).

**`implicit declaration of function 'getauxval'` in `libgcc/config/aarch64/cpuinfo.c` for an aarch64 FreeBSD target with GCC 16.** FreeBSD has `<sys/auxv.h>` without `getauxval`. `0013-freebsd-libgcc-cpuinfo-hwcap.diff` belongs in the patch directory (section 6.3).

**`crtbegin.o: relocation R_X86_64_32 against hidden symbol '__TMC_END__' can not be used when making a PIE object`, on every link of a FreeBSD or a NetBSD target.** The tree takes position independent executables by default for these targets, and the specs of GCC take the start files for them from the patch of the version (section 6.3), which is missing: a GCC version is selected whose directory has no file, or a new version started without one. `freebsd-netbsd-pie-startfiles.diff` belongs in the patch directory of the version, made for its headers.

**`braced spec 'static:crtbeginT.o%s;shared|no-pie|r|shared:;:crtbeginS.o%s;:crtbegin.o%s}' is invalid at ':'`, at the first link of a FreeBSD or a NetBSD target built with GCC 6.5.0 or 7.5.0.** A spec of these targets names `PIE_SPEC` as one case beside `shared`, the form of GCC 8 and later. The two versions have the PIE macros in the form before PR 81523, where `PIE_SPEC` ends in `:;` and stands in a group of its own; the spec parser of GCC 6 takes an empty case as the last choice of a list only (`handle_braces` in `gcc.c`). The patch of the version has to follow `gnu-user.h` of its own tree (section 6.3).

**`expected identifier or '(' before '_Generic'` at the declaration of `memrchr` in `include/libiberty.h`, while building libstdc++ for a FreeBSD 15.2 target, or `lto-plugin.c` for a FreeBSD 15.2 host.** The `<string.h>` of FreeBSD 15.2 defines `memrchr` as a macro, and libiberty.h redeclares the function. `build-Parenthesize-libiberty-redeclarations.diff` belongs in the patch directory of GCC 15 and 16, without a target suffix (section 6.3).

**`Link Time Optimisation is not supported` from the configure of MPFR, in a native or a Canadian build of GCC 13 and older.** The `ar` of the host could not read an LTO object, and the configure of MPFR found no command named `gcc-ar` either. `litecross/Makefile.gcc` gives `ar` and `ranlib` the plugin of the host compiler in these builds (section 7.4); check that `<host>-gcc -print-prog-name=liblto_plugin.so` names a file and that `<host>-ar --help` lists `--plugin`.

**`No rule to make target '../libiberty/pic/libiberty.a'` in all-gcc, with a mingw host and another target.** Under `--enable-host-shared` the compiler links the PIC build of libiberty. GCC 14 and later make libiberty build it for every host; GCC 11 to 13 leave it out for a mingw host, while `gcc/Makefile.in` of GCC 11 to 15 asks for it by the target. The releases from 16.1.0 test the host (upstream commit 823c96905429). The tree has no patch for it: the Canadian build with a mingw host is verified with the default version.

**`macos host smoke error: no Mach-O file in …` after a Canadian build for an x86_64 or an aarch64 host that is not macOS.** `MachOArchSmoke` of `scripts/build.sh` took every host of the two architectures from #12 to 2026-12-25, and the Linux and mingw hosts of the two stopped after a complete build. It checks the macOS hosts alone now (`*darwin*` in the host); a host that is not macOS has no Mach-O file whatever its architecture.

**`'bit_AMX_TRANSPOSE' undeclared` in `gcc/common/config/i386/cpuinfo.h` (GCC 15.3.0), or `'bit_AVX512PF' undeclared` with `bit_AVX512ER`, `bit_PREFETCHWT1`, `bit_AVX5124VNNIW` and `bit_AVX5124FMAPS` (GCC 14 and older), in a native or a Canadian build.** The target libraries are compiled by a cross toolchain of another GCC version than the one being built, and its `cpuid.h` no longer names these bits. `build.sh` prints the two versions before the build. Build the cross toolchain of the GCC version being built first and give the build the `CROSS_DIST_NAME_SUFFIX` of it (section 3.10). The compiler of a newer release is no way around it: GCC 16.2.0 stops with an internal compiler error in `libsupc++/eh_call.cc` of GCC 11.2.0.

**`'fenv_t' has not been declared in '::'` in `libstdc++-v3/include/fenv.h`, in a native or a Canadian build.** The top-level configure gives `-nostdinc++` to the in-tree `xg++` only. Compiled by an installed compiler, the wrapper does `#include_next` into the `fenv.h` wrapper of the installed libstdc++ of the same version, whose include guard skips it together with the C header. `0000-nostdinc.diff` belongs in the patch directory of the GCC version (section 6.3).

**`gcc/system.h:776: error: expected identifier before string constant` in prefix.c, in a build with a mingw host of GCC 11 or 12.** `system.h` defines `abort()` as a macro before prefix.c and diagnostic-color.c include `<windows.h>`, and a method named `abort()` of the COM interfaces in `mshtml.h` is rewritten by it. GCC 13 defines `WIN32_LEAN_AND_MEAN` before the two includes (upstream commit 902c75593032). GCC 11.4.0 and 11.5.0 carry `0007-abort.diff`, which comments the macro out.

**`Cannot compile std module`, with `'powl' has not been declared in 'std'` and the like in `std.cc`, while building libstdc++ of GCC 16 for a FreeBSD target.** The C library bindings of the C++23 named modules list the `long double` functions of `<math.h>` in namespace `std`, where libstdc++ does not declare them for a FreeBSD target. libstdc++ builds the rest and is installed without `std` and `std.compat`, and the build reports success. The 15.1 and the 15.2 sources behave alike.

**`Pthreads are required to build libatomic` while configuring libatomic, or `undefined reference to '__stack_chk_fail_local'`, on an i386 musl target.** The compiler has the stack protector on by default while musl has `__stack_chk_fail_local` in `libc.a` only. `SSP_CONFIG = --disable-default-ssp` belongs in the musl block of `litecross/Makefile.gcc` for these targets (section 6.7); `-fstack-protector-strong` on the command line links `libssp_nonshared`.

**A static C++ program crashes or hangs in `std::condition_variable`, `std::thread` or `std::call_once` on a glibc before 2.34.** libstdc++ and libgcc refer to the pthread functions as weak symbols, and the linker takes nothing out of an archive for a weak reference, so `libpthread.a` of separate members leaves `pthread_cond_wait` and the like out of a static link even with `-pthread`. GCC treats this as intended behaviour and points to the link command ([PR 52590](https://gcc.gnu.org/bugzilla/show_bug.cgi?id=52590), [PR 57740](https://gcc.gnu.org/bugzilla/show_bug.cgi?id=57740), [PR 58909](https://gcc.gnu.org/bugzilla/show_bug.cgi?id=58909)); the toolchain leaves `libpthread.a` as glibc installs it. Link with `-Wl,--whole-archive -lpthread -Wl,--no-whole-archive`, or link dynamically. From glibc 2.34 on, the pthread functions are in libc and the problem does not exist.

**A program built without `-pthread` on a glibc before 2.34.** `std::thread` fails at link time on `pthread_create`, as libstdc++ intends since GCC 13. `std::call_once` throws `std::system_error` with `Unknown error -1` at its first call ([PR 55394](https://gcc.gnu.org/bugzilla/show_bug.cgi?id=55394)), while `std::mutex` and `std::condition_variable` in a program without threads work as no-ops. `-pthread` is the fix.

**`long double` prints wrong on a mingw target.** The printf family of the UCRT prints it as `double`. Pass `-D__USE_MINGW_ANSI_STDIO=1` (section 6.11).

**`cannot convert 'const char*' to 'const wchar_t*'` in `src/filesystem/dir-common.h`, or `no match for 'operator!='` in `bits/fs_path.h`, while building libstdc++ of GCC 8.5.0 for a mingw target.** The Filesystem TS sources of that release pass narrow names to the wide directory functions of Windows. No patch of the tree touches these files, and the release fails the same way without them; GCC 9 rewrote the sources. Verify a change to the libstdc++ of GCC 8 on a musl target, or with GCC 9.2.0 or later on mingw.

**`'…' was not declared in this scope` while building GCC from a tracker of selected commits.** A selected commit needs one that the selection left out, and every section applied cleanly. The GCC tracker carries the whole delta of the tracked directories for that reason (section 3.3).

**A `git` command on a partial clone takes forever.** Each missing object is fetched. Set `GIT_NO_LAZY_FETCH=1` for existence checks. A shallow clone makes `git log --since` and `merge-base --is-ancestor` say "not on branch" for commits that are on the branch; deepen before asking.

**`configure: error: pkg-config not found` under `obj_libxml2/.lc_configured` of a clang build in a container.** The image has no pkg-config, which the configure of libxml2 requires (section 6.13); the workflows add `pkgconf` to `apk add`. A tag that was pushed without the fix is built from a ref that has it: `gh workflow run build-on-clang.yml --ref <branch> -f tag=<tag> -f platforms="<platforms>"` releases into the platform releases of the tag.

**`no matching constructor for initialization of 'isl::id'`, or `no member named 'try_user' in 'isl::id'`, in `isl_test_cpp17.cc` of a Canadian build with a macOS host.** The compiler of the host compiles C++14: the clang of Xcode defaults to it, and the C++17 members of `isl/id.h` are behind `__cplusplus >= 201703L`. The wrappers of `scripts/darwin-host-wrappers.sh` pass `-std=gnu++20`, the default of GCC 16; a wrapper made without it has to be made again.

**`unsupported option '-print-multi-os-directory'` from the compiler of a macOS host.** The clang of Xcode does not know the option, which the configure of libstdc++ and the install of libiberty ask the compiler of the host. The wrappers answer it with `.`, as a GCC without multilibs does; without that answer libstdc++ and libiberty are installed under `<prefix>/<target>/lib/`, which is the same directory, and the lines are harmless.

**Downloaded archives are untrusted input.** Unpack each one into a new, empty directory; keep scripts elsewhere and pass the path as an argument. Run Python that reads them with `-I`.
