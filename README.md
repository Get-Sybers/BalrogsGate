# BalrogsGate

<p align="center">
  <img src="docs/balrogsgate.png" alt="BalrogsGate banner: a wizard with a glowing staff and a sword stands in the way of a huge, burning demon" width="85%">
</p>

Centralised CI for Get-Sybers repositories: reusable, lint-first GitHub Actions
workflows, thin caller templates, and the Ansible collections that drive them, one to
each stage: before a commit, on a pull request, at the merge and before a release.

BalrogsGate is public. It holds only CI definitions: no secrets, security
reports, inventories or caches. Every caller, private or public, pins a
reviewed, immutable `vX.Y.Z` release tag.

- [`.github/workflows/`](.github/workflows/): `reusable-*.yml` workflows and this repository's own `ci.yml`.
  Every caller runs two fast tiers on every event, `reusable-lint.yml` (hooks,
  secrets, a comment budget, PR title) and `reusable-docs.yml` (Markdown,
  offline links, spelling, documents that name what is there), before its technology gate, and ends in
  `reusable-all-green.yml`, the verdict behind the one required check.
  Two [gates that open one another](docs/ci-workflow-standard.md#one-gate-opens-the-next)
  are to take their place. The second is all linting, driven by Ansible.
- [`templates/`](templates/): the caller of the gates (`ci.yml`), thin callers per stack (`ci-go.yml`, `ci-shell.yml`, `ci-ansible.yml`, `ci-container.yml`, `ci-conform.yml`), the caller for a private repository (`private-ci.yml`), release and schedule callers, and the `ci-deployment/` Ansible manifest.
- [`ansible_collections/get_sybers/`](ansible_collections/get_sybers/): the collections, one to each stage: [`pre_commit`](ansible_collections/get_sybers/pre_commit/README.md), [`pull_request`](ansible_collections/get_sybers/pull_request/README.md), [`merge`](ansible_collections/get_sybers/merge/README.md) and [`release`](ansible_collections/get_sybers/release/README.md). Callers install them from GitHub through their manifest.
- [`docs/`](docs/): the [CI workflow standard](docs/ci-workflow-standard.md), [caller implementation guide](docs/caller-implementation.md), [secure release design](docs/secure-release.md) and [how BalrogsGate is tested](docs/testing.md).

## Testing

- **Here**, the CI of every pull request runs the scripts, the Molecule scenarios and each gate
  on a stand-in. `make conform` runs the checks on your own machine.
- **In [BalrogsFurnace](https://github.com/Get-Sybers/BalrogsFurnace)**, an ordinary repository
  calls the gates as any other does. Each of its `case/` branches holds one mistake, and a pull
  request from it shows whether the right gate refuses it.

[How BalrogsGate is tested](docs/testing.md) says how to run both, and when.
