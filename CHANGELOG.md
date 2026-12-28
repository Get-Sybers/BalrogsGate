# Changelog

What a caller of BalrogsGate has to know, in the form of [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
The versions up to v0.9.0 are described in their [releases](https://github.com/Get-Sybers/BalrogsGate/releases).

## [Unreleased]

### Added

- `templates/ci.yml`, where one gate opens the next: `reusable-gate-screen.yml`, then `reusable-gate-lint.yml`.
- Four collections in `ansible_collections/get_sybers/`, one to each stage: `pre_commit`, `pull_request`, `merge` and
  `release`.
- `get_sybers.pre_commit`, which drives the lint gate. It finds the languages of a repository by their
  own files and runs what the repository brings along as an account without rights.
- A check that keeps documents up with the files, in `reusable-docs.yml`, `reusable-checks.yml` and the lint gate. Every
  reusable workflow, role, Go command and page of `docs/` has to be named in a document, and nothing that a pull request
  takes away. **It can turn a repository red that was green:** name what it lists, or set `current: false`.
- A check of `CHANGELOG.md` in the lint gate, so that a release can read it: `## [Unreleased]` first, with its entries under Added,
  Changed, Deprecated, Removed, Fixed or Security, and below it `## [X.Y.Z] - YYYY-MM-DD`, the newest first. `changelog: false`
  switches it off.

### Changed

- The Ansible of every collection follows the Ansible standards, and no role starts a shell. The plays are named after what
  they do: `plan_gate`, `compare_pins`, `compare_rules` and `check_release`. The workflows call them, so a caller changes nothing.

### Fixed

- The search for secrets reads the history of the commit it runs on. It read every branch, so a key in one branch failed
  the runs of all the others.
- Ansible no longer warns that DSA is deprecated. `ansible-core` still imports it, so the Ansible gate, the lint gate and
  the release of a template install `cryptography` below 51, where the caller does not pin it. The release hid the warning
  until now. **A manifest in `.github/ci-deployment/` takes `cryptography==50.0.2` from the template.**

### Removed

- The collection `get_sybers.ci_deployment`. Its plays are in the new collections. **A repository with a manifest in
  `.github/ci-deployment/` changes one line of its `requirements.yml` when it moves to this version:** the entry of
  BalrogsGate is now `git+https://github.com/Get-Sybers/BalrogsGate.git#/ansible_collections/get_sybers/`. Until then the
  run fails and says so.
