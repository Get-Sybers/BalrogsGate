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

### Fixed

- The search for secrets reads the history of the commit it runs on. It read every branch, so a key in one branch failed
  the runs of all the others.

### Removed

- The collection `get_sybers.ci_deployment`. Its plays are in the new collections. **A repository with a manifest in
  `.github/ci-deployment/` changes one line of its `requirements.yml` when it moves to this version:** the entry of
  BalrogsGate is now `git+https://github.com/Get-Sybers/BalrogsGate.git#/ansible_collections/get_sybers/`. Until then the
  run fails and says so.
