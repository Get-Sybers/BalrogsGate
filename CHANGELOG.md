# Changelog

What a caller of BalrogsGate has to know, in the form of [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
The versions up to v0.9.0 are described in their [releases](https://github.com/Get-Sybers/BalrogsGate/releases).

## [Unreleased]

### Added

- A check of tracking markers in the lint gate: `TODO`, `FIXME`, `XXX` and `HACK` are refused in code and in documents, because what is left to do stands in an issue or in the changelog. **It can turn a repository red that was green:** take out what it lists, or set `tracking-markers: false`.
- A check in the lint gate that the documents say what is: a word of a plan or of a status, such as `will` or `not yet`, and a tick box are refused in every `README.md`, the pages right in `docs/` and `AGENTS.md`. **It can turn a repository red that was green:** reword what it lists, or set `plan-wording: false`.

### Fixed

- `reusable-release-go.yml` refuses a link among the archives before it unpacks them. It looked afterwards, and found none where `tar` had written the link out as a file.
- `reusable-release-image.yml` bakes an LXC template once more when the first bake fails, as it builds an image once more. One dropped connection ended a release that the owner had approved, and the approval is good for one run.

## [0.10.0] - 2026-12-28

### Added

- Seven stages, each a gate for the next: Screen, Lint, Build, Unit, Vuln and Integration for a pull request, and Release. `templates/ci.yml` calls the first six as `reusable-gate-<stage>.yml` and is the same file in every repository. Each stage finds what it has to do by itself, and shows its checks as `Stage / technology / task`.
- `templates/vuln.yml`, which searches for new vulnerabilities on a schedule, and `templates/release-version.yml`, an action that runs every stage and then releases the version that the changelog names.
- `reusable-fuzz.yml`, the fuzzing of Go modules. It stands outside the stages, because it blocks nothing.
- `reusable-version.yml`, which reads the version that the changelog names and says what a release would make, and `reusable-go-archives.yml`, which builds the archives of a Go module and checks them. Both may only read.
- The collections `pre_commit`, `pull_request`, `merge` and `release` in `ansible_collections/get_sybers/`.
- `get_sybers.pre_commit.install_tools`, a play that gives any machine the `jq` and the `yq` of GitHub's runner, in the versions that the runner has at the moment.
- A check that the documents keep up with the files, in `reusable-docs.yml`, `reusable-checks.yml` and the lint gate. Every reusable workflow, role, Go command and page of `docs/` has to be named in a document, and nothing that a pull request takes away. **It can turn a repository red that was green:** name what it lists, or set `current: false`.
- A check of `CHANGELOG.md` in the lint gate, so that a release can read it: `## [Unreleased]` first, with its entries under Added, Changed, Deprecated, Removed, Fixed or Security, and below it `## [X.Y.Z] - YYYY-MM-DD`, the newest first. `changelog: false` switches it off.
- A check in the lint gate that images come with a digest and Python packages with checksums. **It can turn a repository red that was green:** `docs/ci-workflow-standard.md` says how each is written.
- A check of comments in the lint gate: at most three lines in a row, and no banner. **It can turn a repository red that was green:** shorten what it lists, or set `comment-block: 0`.
- The outputs `version` and `made` of `reusable-release-version.yml`, and the input `task` of `reusable-conform.yml`.

### Changed

- `reusable-go.yml`, `reusable-ansible.yml` and `reusable-container.yml` lint and then call the stages behind Lint for their technology alone, one after the other. **Their checks have other names: a ruleset has to require `all_green` and no single check.** An image is kept as an artifact of the run for a day.
- The check of a pull request's title reads the title as it is now, so it can be started again once the title is put right. The templates no longer start on an edit.
- The templates `rules.yml`, `update.yml` and `scorecard.yml` start on their schedule and by hand, and no longer on a pull request or a push.
- An image or a template is built and scanned by a job that may only read, and published by one that runs nothing of the repository's and starts no container. **In a public repository GitHub asks the owner once it is scanned, and no longer before it is built.** No `ci-candidate-*` tag gets into the registry any more.
- What pip installs for a controller comes with its checksums, and nothing is taken without one. **A manifest in `.github/ci-deployment/` takes `requirements.txt` from the template.** What bakes an LXC template is held in the same way.
- So do the lists of a caller. **A list that a gate or `reusable-conform.yml` installs has to have every package, those that come along included, at one version and with its checksums:** `docs/caller-implementation.md` says how to compile one. For a collection it also pins `ansible-core` and `ansible-lint`.
- **An entry of `requirements.yml` is pinned to a full commit, with its release as a comment, and no longer to a tag:** `version: <commit> # 1.2.3`. BalrogsGate's own releases stay at their tag.
- govulncheck is built from modules held to their checksums, and `reusable-release-image.yml` builds with images named by their digest.
- The environments of tox-ansible are made from lists with checksums that BalrogsGate has for `ansible-core` 2.19, 2.20 and 2.21. They came from a branch and from whatever was newest. **A `tox-ansible.ini` skips every other version.**
- What writes is a job of its own, which runs nothing of the repository's. **Four callers change something:**
  - `reusable-release-version.yml` and `reusable-release-go.yml` always publish and have no `publish`. To look and publish nothing, call `reusable-version.yml` or `reusable-go-archives.yml`.
  - `reusable-go.yml` has no `fuzz-seconds`. A job beside it calls `reusable-fuzz.yml`.
  - A private repository that releases images takes the job `owner` from `templates/release-template.yml`, and no longer grants `issues: write` to the release itself.
  - `reusable-links.yml` is granted `issues: write` with `report` off as well.

### Fixed

- The search for secrets reads the history of the commit that it runs on, and no longer that of every branch.
- A job that takes over what an earlier one has made no longer prints a deprecation warning of Node.js.
- Ansible is installed with `cryptography` below 51, because it warns with a newer one.

### Removed

- The input `ansible-core`. The list of a collection's toolchain says which one it is.
- The collection `get_sybers.ci_deployment`. **A repository with a manifest in `.github/ci-deployment/` changes one line of its `requirements.yml`:** the entry of BalrogsGate is now `git+https://github.com/Get-Sybers/BalrogsGate.git#/ansible_collections/get_sybers/`. Until then the run fails and says so.
