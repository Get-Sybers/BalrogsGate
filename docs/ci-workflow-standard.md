# CI workflow standard

BalrogsGate implements the reusable workflows that the
[devops-handbook CI pipelines standard](https://github.com/Get-Sybers/devops-handbook/blob/main/repository/20-ci-pipelines.md)
expects its thin callers to call. Each repository keeps a thin caller and the
mandatory configuration files that drive the tools; BalrogsGate owns the jobs, their
order, and the pins of every third-party action and tool. Consume BalrogsGate from a
reviewed release tag through a [pinned thin caller](secure-release.md#how-callers-consume-ci).

## Catalogue

Every reusable workflow is named `reusable-<purpose>.yml`; every caller
template is named after the workflow file it becomes.

| Tier | Reusable workflow | Jobs, in order | Caller template |
|---|---|---|---|
| Plan | `reusable-changes.yml` | Plan whether the technology gate is needed | All `ci-*.yml` |
| 1 Lint | `reusable-lint.yml` | Structure, hooks (prek), secrets (gitleaks history), offline links (lychee), PR title; run in parallel | All `ci-*.yml` |
| 2 Go | `reusable-go.yml` | `make conform` -> build/test every go.work member with GOWORK=off on each platform and govulncheck | `ci-go.yml` |
| 2 Shell | `reusable-shell.yml` | `make conform` (shfmt, shellcheck, bats) | `ci-shell.yml` |
| 2 Ansible | `reusable-ansible.yml` | caller-pinned ansible-lint, pins, changelog, build -> tox-ansible sanity/unit matrices from `tox-ansible.ini` -> molecule, integration matrix | `ci-ansible.yml` |
| 2 Container | `reusable-container.yml` | hadolint -> build caller's Bake target -> scan each publish-candidate platform digest -> promote unchanged digests to GHCR (never on PRs) | `ci-container.yml` |
| 2 Other | `reusable-conform.yml` | `make conform` on chosen runners (Swift, PowerShell, Python...) | `ci-conform.yml` |
| Release | `reusable-release.yml` | lint -> test -> build once -> `staging` -> `production` | `release.yml` |
| Release | `reusable-release-go.yml` | tag ancestry check -> goreleaser -> verified-checksum build-provenance attestation | `release-go.yml` |

The Ansible caller and staged release template opt into the versioned
[Ansible deployment controller](caller-implementation.md#ansible-deployment-controller).
The controller runs with read-only permissions and does not change lint,
`all_green`, artifact promotion, or deployment approvals.
| Schedule | `reusable-links.yml` | Nightly external links into one report issue | `links.yml` |
| Schedule | `reusable-update.yml` | Weekly `prek update --cooldown-days 7` into one PR | `update.yml` |
| Schedule | (inline) | OpenSSF Scorecard; must run in the repository's own workflow | `scorecard.yml` |

## Hierarchy

```text
changes ─┐
lint ────┴─> <technology gate> ─> all_green
```

- `lint` runs first and on every event; it is fast and covers every file.
- The technology gate has `needs: [changes, lint]`. It starts only after lint
  passes, and only when `changes` reports a file it depends on.
- Inside each gate, fast checks run before slow ones (see the catalogue).
- `all_green` needs every job, runs `if: always()`, and fails when any job
  failed or was cancelled. A deliberately skipped gate is green. It is the one
  status check the ruleset requires, so adding a job never changes the ruleset.
- Releases repeat the order: lint, test and build, then promotion through
  `staging` and `production`.

## Running only when needed

Required workflows have no `paths` filters on their triggers, because GitHub
leaves a required check pending when a filtered workflow does not start.
Instead, `reusable-changes.yml` decides inside the run:

- **Pull requests** compare the merge commit with its base; **pushes** compare
  the pushed range. Renames count on both sides.
- **Default scope:** any changed file outside documentation runs the gate.
  Documentation is Markdown, reStructuredText, AsciiDoc, `docs/`, `doc/`,
  licence and authorship files, link-checker and markdownlint config,
  `CODEOWNERS` and issue templates. Lint still runs for documentation.
- **Explicit scope:** `paths` lists shell globs where `*` also matches `/`
  (`*.go`, `scripts/*`). `ci-go.yml` sets an explicit scope. The container
  template includes all files by default because documentation can be part of
  the build context; narrow it only when files are excluded from every target.
  The shell, Ansible and conform templates keep the default scope. List every
  input of a narrowed gate, such as `go:embed` assets.
- **Always run:** changes to `.github/workflows/` or `.github/actions/`,
  schedules, manual runs, merge queues, the first commit, and an unknown base.
- Superseded PR runs are cancelled; runs on `main` are not.

## Conventions

- Third-party actions are pinned to a full commit SHA with a `# vX.Y.Z`
  comment. Tools from outside the Actions allowlist (gitleaks, lychee,
  shellcheck, shfmt, bats, hadolint, trivy) are installed from release archives
  checked against a SHA-256 pinned in the reusable workflow. Go tools use
  `go install`, which verifies them against the Go checksum database; only
  those installation steps allow automatic Go toolchain downloads. Build,
  test and release commands use the Go version installed by setup-go. The Go
  gate uses `go.work` when present, otherwise `go.mod`, to select that version. Workspace
  build/test matrices enumerate every main module reported by `go list -m`, then
  run each member independently with `GOWORK=off`.
- The Go release workflow verifies the tag is reachable from `origin/main`
  before running GoReleaser and requires an explicitly configured SHA-256
  `checksums.txt` manifest (enabled and unsplit) before publishing and using it
  for build-provenance attestation. Prek is installed
  from PyPI with hash-locked wheels for its supported platforms; source
  distributions are not accepted.
- Every job declares least-privilege `permissions` and a timeout, and checks
  out with `persist-credentials: false`. Only publishing and deployment jobs
  get write scopes or OIDC.
- Linter versions come from the repository's `.pre-commit-config.yaml`; BalrogsGate
  pins only the runner-side tools.
- Container callers provide a build target from their `docker-bake.hcl`.
  Before publishing a tag, the workflow requires its commit to be reachable
  from the default branch. The publish path builds and pushes a uniquely tagged multi-platform candidate
  once, verifies its runnable platforms exactly match the requested set, scans
  every platform manifest digest, and only then assigns release tags to the
  exact candidate digest. Because registry digests are scanned after the push,
  the `ci-candidate-*` tag is visible to package readers before it passes and
  remains until package retention or cleanup removes it. Consumers must not use
  candidate tags; restrict package access and configure cleanup accordingly.
  Automatic `latest` generation is disabled;
  `latest` is assigned only by the explicit default-branch rule. Pull requests
  build and scan locally with read-only permissions and never log in to GHCR.

## Differences from the handbook

| Handbook | BalrogsGate | Reason |
|---|---|---|
| Reusable workflows in public `get-sybers/.github`, called `@main` | Public BalrogsGate; private and public callers pin an immutable `vX.Y.Z` release tag | Callers opt into upgrades through reviewed PRs. |
| Lint and technology gate run in parallel | Technology gate `needs` lint and is planned by `changes` | Lint-first hierarchy; the gate runs only when relevant files change |
| `lychee-action`, `trivy-action`, cosign and syft | Checksum-pinned binaries; BuildKit SBOM and provenance plus a GitHub attestation | The Actions allowlist admits Get-Sybers, GitHub and Marketplace-verified creators only (LXC precedent) |
| Trivy SARIF upload | Table gate only | Code scanning upload requires it to be enabled per repository |

## Sources in the fleet

| Source | Pattern adopted |
|---|---|
| devops-handbook `repository/template/10x-github-*` | Thin callers, `must-have` inputs, `all_green`, schedules |
| LXC `ci.yml`, `links.yml`, `update.yml` | prek lint job, change planning, checksum-pinned lychee, report issue, App-token update PR, ansible-test cache key |
| proxmaxxing, FGNW | Collection gate order, immutable `v*` tag ruleset |
| slopMop `ci.yml`, `release.yml` | `make conform` first, platform matrix, checksum-verified artifact promotion |
| GoDFIR-toolz `build-container.yml` | Buildx with the GHA cache and GHCR login for publishing |

## Adopting

1. Apply the repository settings in the [caller implementation guide](caller-implementation.md).
   Add the handbook's mandatory files (`repository/template/000-git` plus the
   stack template) and a `Makefile` with `conform`.
2. Copy the matching `ci-*.yml` and pin an exact release tag.
3. Pilot a documentation-only PR (gate skipped, `all_green` green), a code PR
   (gate runs after lint), and a failing lint PR (gate never starts, `all_green`
   red). Then require `all_green` in the branch ruleset.
4. Add `links.yml`, `update.yml` and `scorecard.yml`; add a release template if
   the repository ships artifacts.

BalrogsGate tests itself with the same shape (`.github/workflows/ci.yml`). Run the
checks locally with `bash .github/scripts/lint.sh` (Go and shellcheck) and
`bash .github/scripts/test.sh` (Ruby, Git, Bash and `jq`).
