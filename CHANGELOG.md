# Changelog

What a caller of BalrogsGate has to know, in the form of [Keep a Changelog](https://keepachangelog.com/en/1.1.0/).
The versions up to v0.9.0 are described in their [releases](https://github.com/Get-Sybers/BalrogsGate/releases).

## [Unreleased]

### Added

- `templates/ci.yml`, where one gate opens the next: `reusable-gate-screen.yml`, then `reusable-gate-lint.yml`.
- The collection `get_sybers.lint`, which drives the lint gate. It finds the languages of a repository by their
  own files and runs what the repository brings along as an account without rights.
