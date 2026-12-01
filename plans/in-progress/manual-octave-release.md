---
kind: plan
title: Publish the latest GNU Octave runtime from GitHub Actions
summary: Let a maintainer discover, build, verify, and release the latest stable GNU Octave runtime with one manual workflow dispatch.
area: deployment
priority: P2
depends_on: []
children: []
affected_files:
  - .github/workflows/release-runtime.yml
  - .github/workflows/build-windows-runtime.yml
  - .github/workflows/build-linux-runtime.yml
  - .github/workflows/build-macos-runtime.yml
  - .github/workflows/build-macos-intel-runtime.yml
  - util/build_octave_runtime.ps1
  - util/verify_octave_runtime.ps1
  - util/build_octave_runtime_linux.sh
  - util/build_octave_runtime_macos.sh
  - util/qualify_linux_runtime.sh
  - util/linux_runtime_tool.py
  - util/macos_runtime_tool.py
  - util/octave_release.py
  - util/octave-release-signers.txt
  - README.md
  - RELEASING.md
---

The workflow and publisher described below are implemented. This plan remains in
progress until its operational acceptance checks are explicitly recorded. For
the current maintainer procedure and release baseline, use
[`RELEASING.md`](../../RELEASING.md).

## Maintainer workflow

Open **Actions → Release latest GNU Octave → Run workflow** on the default
branch. The default run publishes a newer stable Octave version after every
required runtime passes. GitHub computes the Octave version and downstream tag.
The optional **Build only** checkbox runs the same builds and qualification
against the latest stable version, including an already published version, and
keeps the artifacts in the Actions run.

The existing tag-push entry point continues to support deliberate downstream
rebuilds such as `v11.3.0-4` and prereleases.

## Resolve and verify the release inputs

1. Identify the latest stable version from the official
   [GNU Octave download page](https://octave.org/download) and locate its
   signed source tarball in the [GNU archive](https://ftp.gnu.org/gnu/octave/).
   Use the official Windows x64 `octave-<version>-w64.7z` and its signature
   for both Windows profiles. Check that the filenames match the selected
   version. The source release can appear before the Windows archive is
   available.
2. In publish mode, compare the numeric upstream version with the highest
   upstream version found in published downstream tags of the form
   `v<version>-<revision>`. Exclude drafts and prereleases and inspect all
   pages of releases. If the candidate is already covered, finish successfully
   with an Actions summary. Otherwise derive `v<version>-1`. An expected
   upstream file that has yet to appear produces an actionable summary and
   skips the builds. Network, parsing, and signature errors fail the run.
3. Verify each archive's detached signature using a repository-controlled
   keyring of approved upstream signers, then compute the archive SHA-256.
   Record the version, URLs, hashes, and workflow commit SHA in a release
   metadata artifact. Pass the selected inputs to every build and verify the
   digest of the bytes each job actually consumes.

## Build and qualify

Reuse the existing Windows, Linux x64, macOS arm64, and macOS Intel build
workflows. Each platform contributes both the headless and Qt profile to the
standard release workflow.

Make the release's selected version and archive metadata explicit inputs to the
reusable build workflows. Carry the version through packaging, versioned paths
and wrappers, manifests, and smoke tests. Keep the current pinned values as
defaults for the existing standalone workflows and build scripts. For tag-push
releases, require the packaged version to agree with the upstream portion of
the tag so a new tag cannot publish the old pinned runtime.

Use the existing package names and qualification checks, including the current
Linux glibc 2.35 baseline and macOS deployment target and module checks. Verify
the expected runtime version in the Windows build and all available manifests.
The existing FEATool-specific Windows qualification continues to run through
its explicit dispatch, with its separate private inputs.

## Publish and recover

- Run publication in the same Actions run as the builds. Restrict the manual
  publish path to the default branch and give the publisher `contents: write`.
  The tag-push entry point can share the publisher. A tag created using
  `GITHUB_TOKEN` does not start a second tag-push run.
- Serialize publishing across both entry points. Recheck for a published
  release and for tag conflicts before writing. After the full asset set and
  its checksums pass, create an annotated tag at the exact built commit for a
  manual release. Include the selected version and upstream hashes in the tag
  annotation so a retry can verify it even if draft creation failed. Create
  or resume the draft, verify the uploaded asset set, and publish the draft.
- Attach the release metadata to the draft and link the build run in the
  release notes. If an upload is interrupted, the publisher can resume with
  the original run's artifacts. On the manual path, reuse an existing tag or
  draft only when it matches the expected commit and release inputs.
  Upload missing assets and reject any existing asset whose digest differs.
  A retry after successful publication reports the existing release.
- End the run with a summary of the detected version, the release or artifact
  links, or the reason the workflow stopped.

## Implementation and acceptance

1. Parameterize the build and validation paths. Build 11.3.0 with the supplied
   release inputs and verify package names, runtime versions, and compatibility
   checks against the current release baseline. Exercise the existing
   tag-triggered and standalone build paths with their defaults.
2. Add manual dispatch and verify that default publish mode skips the
   already-published upstream version. Run **Build only** with live upstream
   inputs and confirm all artifacts are available. Verify that a missing
   Windows archive skips the build and an invalid signature fails it.
3. Exercise publication in a test repository with an unpublished candidate.
   Confirm a failed build creates no tag, the tag points to the built commit,
   an interrupted upload resumes, and repeat or overlapping dispatches yield
   one published release. Verify that a conflicting tag or asset leaves the
   existing release intact.
4. Document the two dispatch modes and enable publication on the default
   branch after these checks pass.
