# Releasing GNU Octave runtimes

This file is the maintainer runbook for publishing the runtime artifacts built by
this repository. The implementation lives in
[`.github/workflows/release-runtime.yml`](.github/workflows/release-runtime.yml)
and [`util/octave_release.py`](util/octave_release.py).

## Choose the release path

Use **Actions → Release latest GNU Octave → Run workflow** for the normal
upstream-version release. Run it from the default branch with **Build only**
unchecked. The resolver finds the latest stable GNU Octave version, verifies the
official source and Windows archives and detached signatures, and compares that
version with published downstream releases. If the upstream version is newer,
the workflow builds every platform/profile combination and publishes
`v<version>-1` only after all required builds pass.

Use **Build only** when validating the latest stable upstream release without
creating a tag or GitHub Release. This mode also runs when that upstream version
is already covered by a published downstream release, so it is the safe path for
release rehearsals and workflow changes.

Use a pushed tag for a deliberate rebuild of a specific upstream version. Use an
integer suffix for a normal downstream revision, for example `v11.3.0-7`, or a
text suffix for a prerelease, for example `v11.3.0-rc1`. The upstream portion of
the tag selects the GNU Octave inputs. A text suffix makes the GitHub Release a
prerelease; an integer suffix produces a normal release.
The manual dispatch does not accept a version override, so use the tag path when
the release must target a specific version rather than the latest stable release.

For example, after the intended commit is available on the remote:

```bash
git tag -a v11.3.0-7 <commit> -m "GNU Octave runtime v11.3.0-7"
git push origin v11.3.0-7
```

## Before publishing

For a normal manual publish, make sure the intended workflow changes are already
on the repository's default branch. The manual publisher refuses to publish from
another branch. The release workflow is serialized, so manual and tag-triggered
publishers cannot write releases concurrently.

The standalone platform workflows intentionally keep pinned GNU Octave defaults
for development and regression testing. Do not update those defaults merely to
publish a newer upstream version: the release resolver passes the verified
version, URLs, and SHA-256 values into each reusable build workflow.

The current release contract is:

| Platform | Profiles | Release contract |
| --- | --- | --- |
| Windows x64 | `headless`, `qt` | Official GNU Octave Windows x64 distribution |
| Linux x64 | `headless`, `qt` | Ubuntu 22.04 build baseline, glibc 2.35 maximum; Qt also uses the host OpenGL stack and C++ runtime |
| macOS arm64 | `headless`, `qt` | macOS 15 deployment target, ad-hoc signed |
| macOS x64 | `headless`, `qt` | macOS 15 deployment target, ad-hoc signed |

If any row changes, update the build workflow, publisher validation, generated
release notes in `util/octave_release.py`, and the corresponding README section
together.

## What the workflow must show

The resolver job should report the selected GNU Octave version, downstream tag,
verified source and Windows archive hashes, approved signing-key fingerprints,
workflow commit, and whether the run is **publish** or **build only**.

A publish run must then complete all four reusable platform builds: Windows,
Linux, macOS arm64, and macOS x64. Each platform produces both `headless` and
`qt` packages. Publication starts only after all four build jobs succeed.

An expected upstream archive or signature may lag behind the GNU Octave release
announcement. In that case the resolver finishes successfully with a
`not_ready` summary and starts no platform builds. Network, parsing, signature,
or unapproved-signer failures fail the run; review the reported cause before
rerunning it.

## Published assets

Archives use
`featool-octave-runtime-<platform>-<arch>-<profile>.tar.gz`, with a matching
`.sha256` file for every archive. Linux x64 headless additionally publishes
`featool-octave-runtime-linux-x64-headless-runner.tar.zst` and its checksum for
GitHub-hosted runner use. Linux and macOS packages also publish their runtime
manifests separately. Every release includes `release-metadata.json` with the
verified upstream URLs and hashes and the workflow commit used to build the
artifacts.

The publisher validates the complete expected asset set before making the draft
public. It also checks package identity and version, the Linux glibc/build-image
contract, and the macOS architecture/deployment/signing contract.

After publication, verify that the release tag and release page name match the
intended version/revision, `release-metadata.json` names the expected workflow
commit and upstream hashes, and all platform/profile archives and checksum files
are present. For Linux and macOS, confirm the standalone manifest downloads are
present as well.

## Retry and recovery behavior

Publication is designed to be rerunnable. If a draft was created and an upload
was interrupted, rerun the failed workflow job/run using the same release
inputs. Existing assets are accepted only when their bytes match; missing assets
are uploaded. A same-name asset with different bytes is rejected.

For a manual release, an existing tag is reused only when it is the annotated tag
the workflow expects and it points to the exact built commit with matching
release-input metadata. For a tag-triggered release, the pushed tag must point to
the commit that was built. If the release is already public, another run reports
it and makes no changes.

If the upstream version is already published but the runtime implementation has
changed and needs a new release, create and push the next integer revision tag
from the exact commit to publish, for example `v11.3.0-7` after `v11.3.0-6`.
Do not reuse or move an existing release tag.

## When release behavior changes

Keep these files synchronized when changing release behavior:

- `.github/workflows/release-runtime.yml` for orchestration and permissions;
- the reusable platform workflows for package production and qualification;
- `util/octave_release.py` for version selection, asset validation, tag creation,
  release notes, and retry/conflict behavior;
- `util/octave-release-signers.txt` when an independently verified GNU Octave
  release-signing key change is required;
- `README.md` for the public build/runtime contract; and
- this runbook for maintainer procedure.

Do not describe a compatibility floor as current solely because it appears in a
completed plan or an older tag. The active workflows and publisher validation
define the release contract.
