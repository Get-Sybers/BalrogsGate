# Changelog

What a caller of BalrogsGate has to know, in the form of [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
The versions up to v0.9.0 are described in their [releases](https://github.com/Get-Sybers/BalrogsGate/releases).

## [Unreleased]

## [0.10.0] - 2026-12-28

### Added

- `templates/ci.yml`, a CI in which one gate opens the next: `reusable-gate-screen.yml`, then `reusable-gate-lint.yml`. The second finds the languages of a repository by itself and does all its linting.
- A test gate each for Go, Ansible and images, to stand behind the lint gate: `reusable-gate-test-go.yml`, `reusable-gate-test-ansible.yml` and `reusable-gate-test-container.yml`. They lint nothing. The older workflows lint and then call them.
- The collections `pre_commit`, `pull_request`, `merge` and `release` in `ansible_collections/get_sybers/`.
- A check that the documents keep up with the files, in `reusable-docs.yml`, `reusable-checks.yml` and the lint gate. Every reusable workflow, role, Go command and page of `docs/` has to be named in a document, and nothing that a pull request takes away. **It can turn a repository red that was green:** name what it lists, or set `current: false`.
- A check of `CHANGELOG.md` in the lint gate, so that a release can read it: `## [Unreleased]` first, with its entries under Added, Changed, Deprecated, Removed, Fixed or Security, and below it `## [X.Y.Z] - YYYY-MM-DD`, the newest first. `changelog: false` switches it off.
- The outputs `version` and `made` of `reusable-release-version.yml`.

### Fixed

- The search for secrets reads the history of the commit that it runs on, and no longer that of every branch.
- Ansible is installed with `cryptography` below 51, because it warns with a newer one. **A manifest in `.github/ci-deployment/` takes `cryptography==50.0.2` from the template.**

### Removed

- The collection `get_sybers.ci_deployment`. **A repository with a manifest in `.github/ci-deployment/` changes one line of its `requirements.yml`:** the entry of BalrogsGate is now `git+https://github.com/Get-Sybers/BalrogsGate.git#/ansible_collections/get_sybers/`. Until then the run fails and says so.
