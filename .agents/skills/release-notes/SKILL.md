---
name: release-notes
description: >-
  Write clean, user-facing release notes grouped into New, Improvements, and Bug Fixes
  from git history and working-tree changes. Use when preparing releases, updating
  RELEASE_NOTES.txt, or summarizing changes for end users.
---

# Release Notes Writer

Writes crisp, non-technical, end-user release notes organized into **New**, **Improvements**, and **Bug Fixes** without leaking internal implementation details.

## Workflow

1. **Collect the exact changeset**:
   - Inspect commits since the previous release tag:
     `git log <previous-tag>..HEAD --format="%h %s"`
   - If uncommitted changes are part of the release, check `git status --short` and read the changed behavior directly before describing it.
   - Check the target version in `pubspec.yaml` (and `RELEASE_NOTES.txt` / `.github/workflows/release.yml` / installer version files if preparing a release commit).

2. **Filter and translate into user impact**:
   - **Never include** internal symbol names, file paths, class/method names, DB/codec/API implementation details, or build/test trivia unless an end user directly sees or configures them (e.g., default shortcut keys like `Ctrl + Alt + L`, setting names, or supported audio formats).
   - Focus on **what the user can do now**, **what feels better/faster**, and **what broken behavior was fixed**.
   - Keep entries concise: `* **Short Feature Name**: One or two plain-English sentences explaining the benefit.`
   - Consolidate tiny related commits into one clear bullet instead of mirroring commit history 1-for-1.

3. **Structure strictly into three core change sections**:
   Use this layout when updating `RELEASE_NOTES.txt` or drafting GitHub release notes:

   ```markdown
   # 🎵 Looper Player v<version> (Desktop Release)

   <1-sentence high-level summary of the release.>

   ---

   ## New

   * **<Feature Title>**: <Clear description of the new capability.>

   ---

   ## Improvements

   * **<Area Title>**: <Clear description of the workflow, UI, performance, or compatibility upgrade.>

   ---

   ## Bug Fixes

   * **<Fix Title>**: <Clear description of the user-visible issue that was resolved.>
   ```

   - Omit an empty section rather than filling it with filler.
   - When writing `RELEASE_NOTES.txt`, keep the existing **Downloads & Installation** section updated with `<version>` matching `pubspec.yaml` and `.github/workflows/release.yml` artifact filenames.

4. **Verify accuracy before finishing**:
   - Cross-check every bullet against actual commits or files read in the session so no unimplemented or speculative behavior is claimed.
   - Confirm version numbers match across `RELEASE_NOTES.txt`, `pubspec.yaml`, `.github/workflows/release.yml`, and installer config (`windows/installer/looper_setup.iss`).
