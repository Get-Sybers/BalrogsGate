# BalrogsGate

<p align="center">
  <img src="docs/balrogsgate.png" alt="BalrogsGate banner: a wizard with a glowing staff and a sword stands in the way of a huge, burning demon" width="85%">
</p>

Centralised CI for Get-Sybers repositories: reusable, lint-first GitHub Actions
workflows, thin caller templates, and the `get_sybers.ci_deployment` Ansible
controller that plans which gates run and checks release prerequisites.

BalrogsGate is public. It holds only CI definitions: no secrets, security
reports, inventories or caches. Every caller, private or public, pins a
reviewed, immutable `vX.Y.Z` release tag.

- [`.github/workflows/`](.github/workflows/): `reusable-*.yml` workflows and this repository's own `ci.yml`.
  Every caller runs two fast tiers on every event, `reusable-lint.yml` (hooks,
  secrets, a comment budget, PR title) and `reusable-docs.yml` (Markdown,
  offline links, spelling), before its technology gate, and ends in
  `reusable-all-green.yml`, the verdict behind the one required check.
  Two [gates that open one another](docs/ci-workflow-standard.md#one-gate-opens-the-next)
  are to take their place. The second is all linting, driven by Ansible.
- [`templates/`](templates/): the caller of the gates (`ci.yml`), thin callers per stack (`ci-go.yml`, `ci-shell.yml`, `ci-ansible.yml`, `ci-container.yml`, `ci-conform.yml`), the caller for a private repository (`private-ci.yml`), release and schedule callers, and the `ci-deployment/` Ansible manifest.
- [`ansible_collections/get_sybers/`](ansible_collections/get_sybers/lint/README.md): one collection to each stage. `get_sybers.lint` is all linting, and drives the lint gate; the tests and the release get theirs.
- [`.github/ci-deployment/`](.github/ci-deployment/): the `get_sybers.ci_deployment` collection, installed by callers from GitHub through their manifest.
- [`docs/`](docs/): the [CI workflow standard](docs/ci-workflow-standard.md), [caller implementation guide](docs/caller-implementation.md) and [secure release design](docs/secure-release.md).

Run the checks locally with `make lint`, `make test` and `make molecule`, or all of
them with `make conform` (needs Go, Ruby, Git, `gh`, `jq`, `yq`, and the pinned Ansible and
Molecule from `requirements.txt` and `test-requirements.txt` in
`ansible_collections/get_sybers/lint/`).
