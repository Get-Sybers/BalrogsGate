# BalrogsGate

<p align="center">
  <img src="docs/balrogsgate.png" alt="BalrogsGate banner: a wizard with a glowing staff and a sword stands in the way of a huge, burning demon" width="85%">
</p>

Centralised CI for Get-Sybers repositories: reusable, lint-first GitHub Actions
workflows, thin caller templates, and the Ansible collections that drive them, one to
each moment: before a commit, on a pull request, at the merge and before a release.

BalrogsGate is public. It holds only CI definitions: no secrets, security
reports, inventories or caches. Every caller, private or public, pins a
reviewed, immutable `vX.Y.Z` release tag.

```text
Screen ─> Lint ─> Build ─> Unit ─> Vuln ─> Integration ─> all_green
```

[Seven stages](docs/ci-workflow-standard.md#the-seven-stages), each a gate for the next: these six for a pull request, and
Release for a release. Each asks one question, and finds by itself what it has to do in a repository.

- [`.github/workflows/`](.github/workflows/): the stages (`reusable-gate-*.yml`), what else a repository can call
  (`reusable-*.yml`), and this repository's own `ci.yml`. The tiers `reusable-lint.yml` and `reusable-docs.yml`, the workflows
  for one technology and the verdict `reusable-all-green.yml` are for callers that have not moved to the stages.
- [`templates/`](templates/): the caller to copy (`ci.yml`), its schedule (`vuln.yml`) and its release (`release-version.yml`),
  the caller for a private repository (`private-ci.yml`), other release and schedule callers, the `ci-deployment/` Ansible
  manifest, and the callers per stack that came before the stages (`ci-go.yml`, `ci-shell.yml`, `ci-ansible.yml`, `ci-container.yml`, `ci-conform.yml`).
- [`ansible_collections/get_sybers/`](ansible_collections/get_sybers/): the collections, one to each of these moments: [`pre_commit`](ansible_collections/get_sybers/pre_commit/README.md), [`pull_request`](ansible_collections/get_sybers/pull_request/README.md), [`merge`](ansible_collections/get_sybers/merge/README.md) and [`release`](ansible_collections/get_sybers/release/README.md). Callers install them from GitHub through their manifest.
- [`docs/`](docs/): the [CI workflow standard](docs/ci-workflow-standard.md), [caller implementation guide](docs/caller-implementation.md), [secure release design](docs/secure-release.md) and [how BalrogsGate is tested](docs/testing.md).

## Testing

- **Here**, the CI of every pull request runs the tests of `tests/`, the Molecule scenarios and each stage
  on a stand-in. `make conform` runs the checks on your own machine.
- **In [BalrogsFurnace](https://github.com/Get-Sybers/BalrogsFurnace)**, an ordinary repository
  calls the gates as any other does. Each of its `case/` branches holds one mistake, and a pull
  request from it shows whether the right gate refuses it.

[How BalrogsGate is tested](docs/testing.md) says how to run both, and when.
