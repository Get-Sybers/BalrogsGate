# Security Policy

## Reporting a vulnerability

Report it privately, with
[this repository's form](https://github.com/Get-Sybers/BalrogsGate/security/advisories/new),
and not in a public issue.

You get a first answer within 14 days. A vulnerability is fixed in a new release
and disclosed after it in a security advisory, which names you if you like.

## Supported versions

The latest release and the default branch. A fix ships in the next release, and
an older one gets none.

## What a hole here reaches

Every repository that calls these workflows runs what the release it pins holds,
with the permissions it grants. A release is immutable, so a fix is a new
release, and each caller has to take it: Dependabot asks for it the next day.
