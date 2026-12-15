# Publishing on CurseForge

CurseForge project ID: 1799561 (in the TOC as `## X-Curse-Project-ID`).

State: name "ComradeCraft" looked free on 2026-11-11 (curseforge.com/wow/addons/comradecraft
returned 404; no search hit on CurseForge, Wago or WoWInterface). Packaging files are ready
(`.pkgmeta`, `.github/workflows/release.yml`, `LICENSE`, `CHANGELOG.md`). GitHub repo:
github.com/JF10R/comradeCraft (public).

Steps when ready:

1. Create the CurseForge project (World of Warcraft, name ComradeCraft, license MIT).
   Copy its Project ID into `ComradeCraft/ComradeCraft.toc` as `## X-Curse-Project-ID: <id>`.
2. Create a CurseForge API token (CurseForge account > API tokens).
3. Add the repository secret `CF_API_TOKEN`. In CurseForge > Source, keep "No automatic
   packaging": the GitHub workflow packages, CurseForge's packager would upload twice.
4. Tag a version and push it: `git tag v0.1.0 && git push origin v0.1.0`.
   The workflow builds `ComradeCraft-v0.1.0.zip` and uploads it.
   Before tagging, delete any "Not released yet" line under the version heading in
   `CHANGELOG.md`: the whole file is shown on CurseForge.

Project description: the packager does not upload it. Paste docs/curseforge-description.html
in the CurseForge editor's source view; its images point to raw.githubusercontent.com (master),
so nothing needs re-uploading. Use the logo as the project avatar.

Open points:

- The packager detects the game version from `## Interface: 16001`; its README lists 16001
  ("Forever Beta") but the CurseForge version mapping was not tested. If the upload is
  rejected, pass the version explicitly in the workflow (`args: -g 1.60.1`).
- LibDataBroker and LibDBIcon have no license file (see THIRD_PARTY.md).
- `## Version: @project-version@` is replaced in the zip only; a local copy shows the literal.
