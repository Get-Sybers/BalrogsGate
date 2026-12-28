# Caller implementation guide

This guide lists the settings a repository needs before it uses BalrogsGate. It also
says which workflows need credentials. Use it with the
[CI workflow standard](ci-workflow-standard.md) and the
[release design](secure-release.md).

## Credentials at a glance

**CI needs no credential: no deploy key and no personal access token.** One
scheduled workflow, `update.yml`, needs a token, because a pull request has to
be opened by someone for its checks to start.

| Need | Credential | Where it is configured |
| --- | --- | --- |
| Any caller, private or public, calls BalrogsGate's reusable workflows | None. BalrogsGate is public, so callers reference an exact release tag. | Not applicable |
| Lint, technology gates, nightly links, Go releases, container publishing | The automatic `GITHUB_TOKEN`, scoped by each job's `permissions` | No credential to configure; private Go releases have an attestation plan prerequisite (see [Environments](#environments-staging-and-production-only-for-staged-releases)), and a release of an image or a template waits for the owner's yes (see [Images and LXC templates](#images-and-lxc-templates)) |
| `update.yml`: a weekly pin-raise PR that triggers CI | A **fine-grained personal access token** of the repository's owner. A PR opened with `GITHUB_TOKEN` does not run CI. | `UPDATE_PINS_TOKEN`, a secret of the [environment `update-pins`](#environment-update-pins-for-repositories-using-updateyml) |
| `release.yml`: deploy to `staging` and `production` | **OIDC** federation; no stored cloud keys | Cloud trust policy plus environment variables |

The Go and Ansible gates may need to read a private Get-Sybers dependency, such
as a private Go module or a private git source in `requirements.yml`. The
current reusable workflows do not support that. Add a reviewed input to BalrogsGate
that mints a GitHub App token with `contents: read` on that dependency
repository only. A read-only deploy key on the dependency repository is
acceptable only if a GitHub App cannot be used. Do not use a personal access
token; it acts as the user and reaches every repository the user can reach.

## BalrogsGate is public

Anyone can read BalrogsGate's workflows, Ansible collections, documentation
and Actions logs. It therefore stores only CI definitions: no secrets,
security reports, inventories or tool caches (`.gitignore` excludes Ansible
and test caches and vault password files). Security reports are kept
privately, outside this repository. Sensitive Ansible inputs use
[vault](#sensitive-ansible-inputs).

## Required settings in every calling repository

Configure these in the caller repository's **Settings**. "Private" and
"Public" columns mark differences.

### Actions → General

| Setting | Value | Private | Public |
| --- | --- | --- | --- |
| Actions permissions | **Allow Get-Sybers, and select non-Get-Sybers, actions and reusable workflows**, with **Allow actions created by GitHub** enabled and **Allow actions by Marketplace verified creators** off. Under specified actions, list what the repository runs from [elsewhere](#actions-from-elsewhere), each with its full commit and never with a wildcard. The checks need nothing there. | ✓ | ✓ |
| Require actions to be pinned to a full-length commit SHA | Enabled. Action pins stay SHA-based; [this setting still permits reusable workflow tags](https://docs.github.com/en/repositories/managing-your-repositorys-settings-and-features/enabling-features-for-your-repository/managing-github-actions-settings-for-a-repository#allowing-select-actions-and-reusable-workflows-to-run). | ✓ | ✓ |
| Workflow permissions | **Read repository contents and packages permissions**. Each job requests anything more itself. | ✓ | ✓ |
| Allow GitHub Actions to create and approve pull requests | **Off**. The update workflow opens its pull request with the owner's token. | ✓ | ✓ |
| Fork pull request workflows from outside collaborators | **Require approval for all external contributors** | — | ✓ |
| Fork pull request workflows in private repositories | Leave **Send write tokens** and **Send secrets** off | ✓ | — |
| Access (sharing this repository's workflows) | **Not accessible**. Only BalrogsGate shares workflows. | ✓ | — |

### Actions from elsewhere

An action that is neither GitHub's nor Get-Sybers' runs only after the owner has
looked at it, and only in the commit that was looked at. So the list of allowed
actions holds `owner/action@<full commit>`, never `@*`, a tag or a branch. A
workflow that names anything else does not start, and the page of its run says
which action it was.

| Workflow | Actions from elsewhere |
| --- | --- |
| Every check: the six stages, fuzzing, the tiers lint and docs, Ansible, Go, shell, conform, container | none |
| `scorecard.yml` of a public repository | `ossf/scorecard-action` |
| `reusable-release-image.yml` | `docker/login-action`, `docker/setup-buildx-action`, `docker/setup-qemu-action`, `sigstore/cosign-installer` |

Take the commits from the workflows themselves; those of
`reusable-release-image.yml` stand in the release of BalrogsGate that you call.
Dependabot's pull request for a newer commit does not start either until the list
has it. That is the moment to look at what changed.

### Rules → Rulesets

Apply both with `scripts/apply-rulesets.sh` from the
[handbook template](https://github.com/Get-Sybers/devops-handbook/tree/main/repository/template/100-github),
or import them through the UI.

| Ruleset | Target | Rules |
| --- | --- | --- |
| `protect main` | `~DEFAULT_BRANCH`, nobody is exempt | Every change through a pull request, merged in any of the three ways. Required status check **`all_green`** from GitHub Actions (integration 15368), and **Require branches to be up to date before merging**. No deletion, no force-push. |
| `tags: immutable` | `refs/tags/v*`, `refs/tags/*/v*` | No update and no deletion. If releases are cut by pushing a tag, also restrict creation to the maintainer. |

**An up-to-date branch** is what lets nothing run after a merge: what was tested is then exactly what
is on `main`. When `main` has moved on in the meantime, GitHub offers *Update branch*, and the stages run
once more.

**Exempt nobody**, the owner neither. An agent or a script that works with the
owner's login is then held to the same rules.

**No approval is required.** GitHub lets no author approve their own pull request,
so a sole maintainer could merge nothing. Where other people can write, a branch
protection rule beside the ruleset (*Settings → Branches*) asks for one approval
and leaves administrators out.

Nothing applies a ruleset for a repository, so `rules.yml` checks that it was
done. Every night it reads the rules GitHub
enforces and fails when the default branch does not require `all_green` from
GitHub Actions, or when a file under `.github/rulesets/` differs from the
ruleset of its name on GitHub or names one that does not exist. Only what a
file says is compared, so a parameter GitHub adds on its own is no
difference. Bypass actors are compared when the run's token is shown them,
which the token of a workflow is not: check those by hand when a ruleset
changes.

**Apply first, merge second.** The owner applies the new rules on GitHub before a rule
file that changes is merged, or the check fails the next night. The check reads and
changes nothing.

Never require `tested / Every changed file is tested`. It fails by design on
a pull request that changes a file no CI job can run, and names it, so that
the pull request says how the file was proven. A required check that such a
change could never meet would only teach people to route around it.

Require only `all_green`, and never a single check: which ones there are depends on
what is in the repository. In `ci.yml` it waits for every stage, and a caller that adds
a job of its own adds it to the `needs` of `all_green`.

In a `ci-*.yml` it passes on the result of `verdict`, which is BalrogsGate's
`reusable-all-green.yml`: there a job of the caller's own goes into `verdict`'s
`needs`, and into its `not-needed` expression if the plan decides whether that job
runs. These templates also run on `merge_group`, for a merge queue.

### Environments `staging` and `production` (only for staged releases)

| Setting | `staging` | `production` |
| --- | --- | --- |
| Deployment branches and tags | **Selected branches and tags**: tag rule `v*` | Same |
| Required reviewers | Not needed | Independent reviewer, with **Prevent self-review** |
| Allow administrators to bypass | Off | Off |
| Environment variables | Non-secret cloud identifiers (project, role, provider) | Separate production identifiers |
| Environment secrets | None when OIDC is used | None when OIDC is used |

Private repositories owned by a personal account need **GitHub Pro** to
configure environments and their deployment branch/tag restrictions. GitHub
Free cannot configure these for private repositories, so deployment-side
approval alone does not make this setup usable.

Required reviewers, administrator bypass control and wait timers apply only
to **public** repositories on Free, Pro and Team plans. For a private
repository on Pro or Team, enforce production approval at the deployment
target. Do not configure the production cloud role until then.

`release-go.yml` uses no environment. It always generates artifact
attestations, which require **GitHub Enterprise Cloud** for private
repositories, so private personal-account callers cannot use it unchanged.
The environment `release` of images and LXC templates is described in
[their own section](#images-and-lxc-templates).

### Environment `update-pins` (for repositories using `update.yml`)

| Setting | Value |
| --- | --- |
| Deployment branches and tags | **Selected branches and tags**: the default branch and nothing else |
| Allow administrators to bypass | Off |
| Required reviewers | None: the run is a schedule |
| Environment secrets | `UPDATE_PINS_TOKEN` |

The token is a fine-grained personal access token of the repository's owner
with **Contents: read and write** and **Pull requests: read and write** on the
repositories that use `update.yml`. It gets no **Workflows** permission, so a
raise can never change a workflow. The workflow warns thirty days before the
token runs out.

Keep it as a secret of this environment and never as a secret of the whole
repository: a workflow on any other branch is refused the environment, and the
token with it. `reusable-update.yml` adds the second half. The job that
installs and runs the updaters is never given the token, and the job that is
given it has no checkout and runs only the runner's own `gh` and `jq`. It
takes the changed files from the first job as text, holds them to the files
the caller named, and commits them through GitHub's API, which signs the
commit.

The caller's own `command` finds another token in `GITHUB_TOKEN`: the job's
own, which may read this repository and nothing else. A command that asks
GitHub's API for the releases of other projects needs one, because GitHub
answers few requests without.

A GitHub App would keep the owner's name off the pull request. Its private
key exists only as a file that GitHub lets a browser download once, and
BalrogsGate carries no App path because none could be tried. Where that file
can be brought to the secret, an App token can take the token's place by
changing the steps that are given it.

### Secrets and variables

| Name | Scope | Used by | Notes |
| --- | --- | --- | --- |
| `UPDATE_PINS_TOKEN` | Secret of the environment `update-pins` | `update.yml` | The owner's fine-grained token, as described above. Never a repository secret. |
| Cloud identifiers | `staging` / `production` environment variables | `release.yml` deploy script | Non-secret |

Personal accounts have no organization-level secrets, so set up the
environment and its secret in each repository that uses `update.yml`. Never
use `secrets: inherit`. The caller passes the one token by name, and its value
reaches only the job that sets the environment.

Configuration variables are available through the `vars` context, not
automatically as shell environment variables. Before `deploy.sh` can use cloud
identifiers, add explicit mappings to the `env` of the deploy step in both
`deploy-staging` and `deploy-production` in `reusable-release.yml`, for example
`CLOUD_ROLE: ${{ vars.CLOUD_ROLE }}`. Define the variable separately in each
environment; the current workflow passes only `DEPLOY_ENV` and
`RELEASE_ARTIFACT_PATH` to the script.

### Code security

Enable **Dependabot alerts**. For public callers, enable **Private vulnerability
reporting**, whose form `SECURITY.md` links, **secret scanning** and **push
protection**. Repository-level secret scanning and push protection
are unavailable for private Get-Sybers personal-account repositories; private
repository support requires organization ownership and GitHub Secret
Protection on an eligible plan. The existing gitleaks CI gate detects secrets
in Git history after a push; it is not equivalent to push protection.
Commit `.github/dependabot.yml` from the handbook template, keeping the
`github-actions` ecosystem. It is what raises BalrogsGate, so let it look every
day, and take BalrogsGate out of the cooldown that holds other releases back:

```yaml
version: 2
updates:
  - package-ecosystem: github-actions
    directory: /
    schedule:
      interval: daily
    cooldown:
      default-days: 7
      exclude:
        - Get-Sybers/BalrogsGate*
    commit-message:
      prefix: "chore(deps)"
    groups:
      # Every `uses:` line of BalrogsGate in one pull request, apart from the rest.
      balrogsgate:
        patterns:
          - Get-Sybers/BalrogsGate*
      github-actions:
        patterns:
          - "*"
```

The prefix makes the titles of its pull requests Conventional Commits, which the
lint tier asks for. Without one Dependabot copies the style of the history. Where
every pull request has to add a line to the changelog, exempt Dependabot's: it
cannot write one.

The lint tier checks both halves (`latest-release`): every pin of BalrogsGate
has to name its latest release, and Dependabot has to look for the next one. A
new release is a warning at first and fails after `latest-release-grace-days`,
three unless you say otherwise, so that Dependabot has time to raise it. Update
the Ansible manifest together with the workflow references, in one PR.

### Releases and packages

- **Releases → Enable release immutability** for repositories that publish
  GitHub releases. For Go callers, first migrate the release workflow to upload
  GoReleaser assets to a draft release and publish it last. The supplied Go
  workflow starts after publication and cannot upload assets to an immutable
  release.
- The first container publish creates the GHCR package
  `ghcr.io/get-sybers/<repo>` linked to the repository. Its visibility follows
  the package settings, not the repository. Review it after the first publish.

## Files in the calling repository

Keep CI configuration in `.github/` or, as the handbook lays it out, at the
root, under the same file name; when both exist, `.github/` wins. That covers
`.pre-commit-config.yaml`, `.yamllint`, `.markdownlint-cli2.yaml`,
`lychee.toml`, `.lycheeignore`, `.gitleaks.toml`, the typos file,
`.golangci.yml` and `.hadolint.yaml`, plus any `must-have` file. Hooks that read a moved file need
its path in `args` (for example
`args: [--config, .github/.markdownlint-cli2.yaml]` on markdownlint-cli2, and
`-c .github/.yamllint` on yamllint); run prek locally with
`prek run --config .github/.pre-commit-config.yaml`. `.editorconfig`,
`.gitattributes` and `.gitignore` stay at the root, where git and editors read
them; `SECURITY.md` may sit at the root, in `.github/` or in `docs/`. lychee
reads `.lycheeignore` from the working directory only, so with
`.github/lychee.toml` put exclusions in its `exclude` list instead.

| File | Source | Required for |
| --- | --- | --- |
| Mandatory files: `.pre-commit-config.yaml`, `.editorconfig`, `.gitattributes`, `.gitignore`, `.yamllint`, `.markdownlint-cli2.yaml`, `lychee.toml`, `.gitleaks.toml`, `.github/CODEOWNERS`, `.github/dependabot.yml`, `LICENSE`, `README.md`, `CHANGELOG.md` with `## [Unreleased]`, unless antsibull-changelog writes it from `changelogs/`, `SECURITY.md` (any of these may sit under `.github/` as described above) | Handbook `repository/template/000-git` and `100-github` | `reusable-lint.yml` (the Structure job); `.pre-commit-config.yaml` holds [the hooks that every repository runs](ci-workflow-standard.md#the-hooks-that-every-repository-runs), `markdownlint-cli2` for `reusable-docs.yml` among them |
| Optional: `_typos.toml` (or `.typos.toml`, `typos.toml`) | The repository | `reusable-docs.yml` spelling: accepted words, `[files] extend-exclude` |
| Optional: `.sccignore` | The repository | `reusable-lint.yml` comment budget: files exempted, one per line, each with a comment saying why |
| Stack files: for Go, each module's `go.mod` and `.golangci.yml` (with golangci-lint pinned in `.pre-commit-config.yaml`); for shell and other stacks, a `Makefile` with `conform` | Handbook stack template | The technology gate |
| `docker-bake.hcl` and `.hadolint.yaml` | The repository | Container images: the Bake file lists every image, the other file says which hadolint rules the images break on purpose, and why |
| `.github/workflows/ci.yml` | `templates/ci.yml`, with [the stages](#the-stages); or [`templates/private-ci.yml`](#a-private-repository). `templates/ci-<stack>.yml` is for a repository that has not moved | Every repository |
| `.github/workflows/vuln.yml` | `templates/vuln.yml`: Build and Vuln once a week, or more often for what is deployed | Every repository with Go modules or images |
| `.github/workflows/links.yml`, `update.yml` | `templates/` | Recommended for private and public callers |
| `.github/workflows/rules.yml`, with the rules as `.github/rulesets/main.json` and `tags.json` and the [controller manifest](#ansible-deployment-controller) | `templates/rules.yml`; the rule files from the handbook template | Every repository that requires `all_green` |
| `.github/workflows/scorecard.yml` | `templates/` | Every public repository: the [OpenSSF practices](ci-workflow-standard.md#openssf-practices) |
| The content of `SECURITY.md` | `templates/SECURITY.md` | Every repository, for the same reason |
| `.github/workflows/release.yml` with `.github/scripts/{lint,test,build,deploy}.sh` | `templates/release.yml` | Staged releases |
| `.github/workflows/release.yml` with `.goreleaser.yaml` | `templates/release-go.yml` | Go releases |
| `.github/workflows/release.yml` | `templates/release-image.yml` or `templates/release-template.yml` | [Images and LXC templates](#images-and-lxc-templates) |
| `.github/workflows/release.yml` | `templates/release-version.yml`: [releasing the version the changelog names](#releasing-the-version-the-changelog-names) | Repositories that release by raising a version |

Every caller replaces `REPLACE_WITH_BALROGSGATE_VERSION` with an exact,
published `vX.Y.Z` release tag; see [How callers consume CI](secure-release.md#how-callers-consume-ci).

### Ansible deployment controller

The Ansible CI and staged release templates run plays of BalrogsGate's collections
`get_sybers.pull_request` and `get_sybers.release`, and `rules.yml` one of `get_sybers.merge`.
The collections are not vendored. Each caller of these keeps a two-file manifest in
`.github/ci-deployment/`, copied from `templates/ci-deployment/`. The lint gate of `ci.yml`
needs none: it takes `get_sybers.pre_commit` from the commit of BalrogsGate that it is of itself.

| File | Contents |
| --- | --- |
| `requirements.txt` | Exact pip pins for the Ansible runtime (`ansible-core` and its dependencies), each with its checksums. pip installs nothing that is not listed, and nothing without one |
| `requirements.yml` | The collections of BalrogsGate in one entry, plus any other collections or roles, pulled from GitHub |

Replace `REPLACE_WITH_BALROGSGATE_VERSION` in `requirements.yml` with the same
exact release tag used in the caller's `uses:` lines. The BalrogsGate
entry requires `vX.Y.Z`. All other entries must use a
`git+https://github.com/<owner>/<repo>.git` source pinned to a full commit SHA
(40 or 64 hex characters):

- **Collections:** `type: git`, `version: <SHA>`, optionally with a
  `#/<subdirectory>/` suffix.
- **Roles:** `name`, `src` and `version: <SHA>`.

The installer rejects branches, version ranges, rolling tags, Galaxy names
and other hosts. Only BalrogsGate can use an exact release tag. List every
required role, including transitive dependencies, explicitly in the manifest.
`ansible-galaxy collection install --offline` and `ansible-galaxy role install --no-deps`
then clone each source into `$RUNNER_TEMP/ansible`, so no Galaxy server is
contacted. That directory is removed when the job finishes, even after a
failure.

Land `.github/ci-deployment/` on the caller's default branch **before**
enabling the opt-in caller workflows. Protect this path with the same review
requirements as `.github/workflows/`, and update the manifest and the
workflow pins together in reviewed changes. On pull requests targeting the
default branch the controller comes from the PR's base commit, not the merge
tree; on other CI events it comes from the default branch itself. The candidate
checkout is only read as Git data. The controller checks the PR number, merge
ref, SHA and both merge parents before creating an in-memory localhost-only
inventory target.

The opt-in planner supports newline-separated literal, `*` and `?` patterns
(`*` can span directories), for `paths`, for `not-needed` and for the patterns of
`not-run`. With no `paths`,
a change skips the technology gate only when every changed file is
documentation or matches `not-needed`; workflow, action and controller changes
always run it. With `paths`, a tracked file that neither list places and that
is not documentation fails the plan, as in the shell planner. Missing push
history and drift events run the gate conservatively. Invalid PR metadata or a
failed PR comparison fails CI. The controller needs Git, `yq` (preinstalled
on GitHub-hosted Ubuntu runners), Python 3.12, pip access for the runtime, and
anonymous HTTPS access to every GitHub source in the manifest. No deploy key or
token is used, so every manifest source must be public, as BalrogsGate is. Existing callers not setting `ansible-plan` or
`ansible-preflight` retain their existing adapters.

### Sensitive Ansible inputs

The controller receives only GitHub event metadata, which is not secret. If a
caller ever needs to pass sensitive values, use the native Ansible way, as the
[handbook](https://github.com/Get-Sybers/devops-handbook/blob/main/ansible/10-best-practices.md)
requires:

1. Encrypt the values with `ansible-vault encrypt` (AES256) into
   `.github/ci-deployment/vault.yml`. Never commit them in plaintext, and never
   pass them through `env`, `-e` or a command line.
2. Store the vault password as the caller secret `ANSIBLE_VAULT_PASSWORD` and
   pass only that secret to the reusable workflow:
   `secrets: { ANSIBLE_VAULT_PASSWORD: ${{ secrets.ANSIBLE_VAULT_PASSWORD }} }`.
   Never use `secrets: inherit`.

The workflow writes the password to a `0600` file under `$RUNNER_TEMP/ansible`,
removes it from the environment and passes `--vault-password-file`. The
`pull_request_context` role refuses a plaintext `vault.yml` on every event. Pull request
planning does not decrypt the file. On other events it loads the file with
`no_log` into the single host variable `pull_request_secrets`, so the file
cannot override validated inputs; a missing or incorrect password fails closed.
The temporary directory is removed after the job, even after a failure.

The controller also runs with a fixed runtime. It takes its inputs from the inventory that
each collection brings along, which reads them from the environment of the step. It never loads an
`ansible.cfg`, gathers no fact but the user of the run, uses only an in-memory fact cache, and writes
no retry files or syslog entries. Its log shows only changes and errors, and
its sole output is the `run=true|false` decision.

### Naming what CI cannot run

A gate that runs proves nothing about a file it cannot run: a play that needs
a live machine, a script only a release runs, a workflow that starts on a
schedule. List such files in the planner's `not-run` input, one glob and its
reason to a line, and add this job to `ci.yml`, beside the others and with
nothing waiting for it:

```yaml
  tested:
    needs:
      - changes
    uses: Get-Sybers/BalrogsGate/.github/workflows/reusable-tested.yml@vX.Y.Z
    permissions:
      contents: none
    with:
      untested: ${{ needs.changes.outputs.untested }}
```

On a pull request it fails when a changed file is one of those, or a workflow
that does not start on a pull request, and names each with its reason. A red
`tested` is work to do: give the file a test CI can run, or say on the pull
request how it was proven. The caller templates do not carry the job, since
the list is the caller's to write: add the job together with the first entry
in `not-run`.

### The stages

`templates/ci.yml` is the same file in every repository. It calls
[the stages](ci-workflow-standard.md#the-seven-stages) one behind the other, and each finds what it has to do by itself. It
works as it is. What a repository wants otherwise it tells the stage with `with`:

| Input | Of | For |
| --- | --- | --- |
| `go-platforms` | Build, Unit | The runners of every Go module, as a JSON list: `'["ubuntu-24.04", "macos-15"]'`. Without it, Linux on x64 and Arm |
| `go-tags` | Lint, Build, Unit | Sets of build tags, separated by spaces. A comma joins the tags of one set |
| `go-cross` | Build | Other platforms, such as `windows/amd64`, that every module also has to build for with cgo off |
| `go-vet-flags`, `go-get-accessors` | Lint | Extra flags for `go vet`, and Get names for a module that mirrors a foreign API |
| `ansible-python` | Lint, Build, Unit, Integration | The version of Python that a collection's toolchain runs on |
| `version-arg` | Lint, Build | [Images with a version of their own](#images-with-a-version-of-their-own) |
| `bake-target` | Build, Vuln, Integration | Another group or target of `docker-bake.hcl` than `default` |
| `test-script` | Integration | The script that tests an image, with `{image}` for its name, as in `{image}/test/contract_test.sh`. Without it Integration warns that nothing tests whether the image works |
| `ansible-molecule`, `ansible-tox` | Integration | `false` leaves the scenarios out, or the integration environments |
| `ansible-token` | Integration | `true` gives the scenarios the token of the run in `CI_GITHUB_TOKEN`. It may read contents and nothing more |

```yaml
  build:
    name: Build
    needs:
      - lint
    uses: Get-Sybers/BalrogsGate/.github/workflows/reusable-gate-build.yml@vX.Y.Z
    permissions:
      contents: read
    with:
      go-platforms: '["ubuntu-24.04", "macos-15"]'
```

**A stack that no stage knows**, such as Swift or Python, runs a target of its Makefile in the stage that it belongs to. The
job has the name of the stage, and `task` says what the check is shown by. It stands under `needs` of the next stage and of
`all_green`:

```yaml
  unit-swift:
    name: Unit
    needs:
      - build
    uses: Get-Sybers/BalrogsGate/.github/workflows/reusable-conform.yml@vX.Y.Z
    permissions:
      contents: read
    with:
      task: Swift / unit tests
      target: unit
      runners: '["macos-15"]'
```

**An image goes from Build to Vuln and Integration as an artifact of the run**, which is deleted after a day. In a private
repository it counts towards the storage of the account for that day.

**To move from a `ci-<stack>.yml`:** copy `templates/ci.yml`, and `templates/vuln.yml` in place of its schedule. Give the
inputs of the old gate to the stages by the names above, drop the ones that are true by themselves, such as `molecule: true`,
and [let `main` take up-to-date branches alone](#rules--rulesets). A `release` job in the old file becomes
[an action of its own](#releasing-the-version-the-changelog-names).

The [`ci.yml` of BalrogsFurnace](https://github.com/Get-Sybers/BalrogsFurnace/blob/main/.github/workflows/ci.yml) is this
template in a repository with Go, Ansible, shell and an image. It names BalrogsGate at `main`, which is for
[trying BalrogsGate out](testing.md#in-balrogsfurnace) alone: yours names a release.

### More than one gate

A repository of several stacks calls a gate for each, all of them beside one
another behind `changes`, `lint` and `docs`. Every one is in `verdict`'s
`needs`, and every one that the plan can leave out is in its `not-needed`:

```yaml
      not-needed: ${{ needs.changes.outputs.run == 'false' && 'go ansible conform' || '' }}
```

One plan answers for all of them. Where the tests of one stack read the files
of another, or the documentation, let every change run every gate with
`paths: "*"`.

### A collection that is not the whole repository

`reusable-ansible.yml` takes the collection's directory in `collection`.
`galaxy.yml`, `requirements.yml` and the rest of the layout are read there,
while ansible-lint runs at the repository's root and covers every play and
role in it. `requirements.yml` lists the collections by their GitHub repositories,
those they depend on included: see [Ansible comes from GitHub](ci-workflow-standard.md#ansible-comes-from-github).

```yaml
    with:
      collection: ansible/collections/my_namespace.my_collection
      requirements: requirements.txt
      pins: false
      changelog: false
      tox: false
```

| Input | Meaning |
| --- | --- |
| `requirements` | The pip file of the toolchain, from the repository's root: `ansible-core`, `ansible-lint` and the rest, [with checksums](#lists-of-python-packages) |
| `pins`, `changelog`, `tox` | Parts of the standard layout: `scripts/check_pins.py`, `changelogs/`, `tox-ansible.ini`. Switch off what the collection does not have; the gate fails for a part that is there and switched off |

### Lists of Python packages

Every list that a gate installs has each package at one version and with its checksums,
those that come along included. Write what is needed into a short file, and compile the
list from it:

```text
# test-requirements.in
--only-binary :all:
ansible-core==2.21.7
ansible-lint==26.11.1
cryptography<51
```

```sh
uv pip compile --universal --generate-hashes --emit-build-options --python-version 3.12 \
  test-requirements.in -o test-requirements.txt
```

Dependabot raises both files with `package-ecosystem: uv`. For a collection the list holds
`ansible-core` and `ansible-lint`, `tox` and `tox-ansible` where there is a `tox-ansible.ini`,
`antsibull-changelog` where there are fragments, and `molecule` where there are scenarios.

### Rules that are one repository's alone

What no gate knows stays with the repository, as a target of its Makefile, and
`reusable-conform.yml` runs it: in the stage that it belongs to, [as above](#the-stages), or
beside the other gates of a `ci-<stack>.yml`:

```yaml
    with:
      python: "3.13"
      python-requirements: requirements.txt
```

`python`, `python-requirements` and `ansible-requirements` name what the
target needs installed, `target` another target than `conform`, and
`timeout-minutes` how long it may take. Leave out of the target what a gate
already does, and say in the Makefile where the rest runs.

### What the Go gate can be asked for

Without being asked, `reusable-go.yml` holds every module to the Go standard's
structure. Behind that Build runs `go generate` where a module has a directive and fails when a
file changes, and it fetches each module as Go's proxy would serve it and builds it
from outside. Five inputs add to that. [The stages](#the-stages) have the same under other names:

| Input | Adds |
| --- | --- |
| `platforms` | The runners every module is built and tested on, as a JSON list; `windows-2025` and `macos-15` beside the two for Linux |
| `cross` | GOOS/GOARCH pairs, as in `windows/amd64 darwin/arm64`: every module is also built for each with cgo off, as Go's proxy would serve it |
| `tags` | Build-tag sets, as in `fuse integration,slow`: every module is also linted, built and tested with each, and built with each as Go's proxy would serve it |
| `vet-flags` | Flags for `go vet`, as in `-unsafeptr=false` |
| `get-accessors` | Accepts exported `Get` names, for a module that mirrors a foreign API |

The files the lint tier requires of every repository are listed above; name
what a Go repository needs beside them in the lint tier's `must-have`.

### Fuzz tests

What reads a file, a message or an answer from outside can have a
[fuzz test](https://go.dev/doc/security/fuzz/), a function `FuzzXxx` in a
`_test.go` file. It names a few inputs to start from and says what holds for
every input: the parser returns and does not panic, it stays within its limits,
it gives the same answer twice. Go makes up the rest.

Without being asked, nothing makes up inputs: in Unit, `go test` runs each fuzz test on
its first inputs and on those below `testdata/fuzz/`, like any other test. Fuzzing is a
workflow of its own and stands outside the stages, because it blocks nothing:

- **For a change** each test runs half a minute. **On a
  schedule** it runs five minutes, and takes up the inputs that earlier runs
  found interesting, so it gets further from night to night.
- **When an input breaks one**, the run logs an issue and stays green. The issue
  says where to look, which repair this kind of failure asks for, what happened,
  and how to repeat it with the input. Each fuzz test has one issue: what is
  found again adds nothing, and another place in the code is added to it. The
  issue is as public as the repository and the log of the run.
- **Commit the input with the repair**, below `testdata/fuzz/` where the issue
  says. From then on `go test` runs it every time, and there it fails the run.
- A module without a fuzz test gets a warning, and so does a test that tried
  fewer than ten inputs. Tests that do not build fail the run.

It is a job in `ci.yml` that `all_green` does not wait for, or in `vuln.yml` for a
schedule, and it is granted the permission to log the issue:

```yaml
  fuzz:
    name: Fuzz
    needs:
      - unit
    uses: Get-Sybers/BalrogsGate/.github/workflows/reusable-fuzz.yml@vX.Y.Z
    permissions:
      contents: read
      issues: write
```

`seconds` and `seconds-scheduled` change how long it runs. Beside `reusable-go.yml` it is
the same job, and needs the one that calls that workflow.

What a fuzz test finds is a lead and no proof, and neither is a repair that only
the test itself confirms: hold it against a real file or another program.

For a pull request from a fork GitHub takes the permission away. Then the summary of the
job that fuzzes holds the text of the issue, and a warning says so.

#### Writing one that finds something

- **Start from valid inputs**, one for each branch that matters. From random
  bytes the fuzzer hardly gets past a magic number or a checksum: test the code
  behind it as well.
- **For records, swap one value.** Take a valid record and put an odd value in
  the place of one of its values: `null`, `1e999`, `NaN`, a list, a very long
  text, half of a surrogate pair. In one engine random bytes found one fault, and
  this way found the others.
- **Say more than "it does not panic"**: nothing is lost, what is written can be
  read back, two ways to work something out agree.
- **Give it a limit of its own.** Go ends an input that runs without end together
  with the run and reports nothing. Count the steps, or limit the time.
- **Run the program on real files too.** A fuzz test holds only what somebody
  thought of saying.

This follows [OSS-Fuzz](https://google.github.io/oss-fuzz/), Google's service for
open source. It takes a project only if it has a significant user base or is
critical to the world's infrastructure. For one that has grown to that, it runs
the same Go fuzz tests on its own machines.

### Releasing the version the changelog names

A repository that releases by raising its version copies `templates/release-version.yml` as
`release.yml`. It is an action that somebody starts by hand. It reads the version and its notes, calls every
stage of `ci.yml` on the commit that is released, and then makes the tag and the release:

| Started | It |
| --- | --- |
| Without `publish` | Shows the version and its notes, runs every stage, and publishes nothing |
| With `publish`, on `main` | Does the same, and publishes once all of it has passed |

What only a release needs is a job between `stages` and `publish`, and `publish` waits for it.

A repository with a `ci-<stack>.yml` may have a job in that file instead. It waits for `all_green` and is no
part of the gate, so `verdict` does not need it. Then every merge that raises the version releases it:

```yaml
  release:
    needs:
      - all_green
    if: github.event_name == 'push' && github.ref == 'refs/heads/main'
    uses: Get-Sybers/BalrogsGate/.github/workflows/reusable-release-version.yml@vX.Y.Z
    permissions:
      contents: write
    with:
      names: version.go
```

The newest `## [X.Y.Z] - date` section of `CHANGELOG.md` is the version. When
the tag `vX.Y.Z` is not there yet, the job makes it and the GitHub release on
the commit the run is for, with the section as the notes and GitHub's list of
what was merged after it. A run for a version whose tag is there does
nothing. `names` lists files that have to carry the same version, one to a
line, such as the Go file that holds a `Version` constant: the job fails when
one does not, whichever of the two was raised alone. `changelog` names
another file than `CHANGELOG.md`.

`go-modules` names the folders that hold a Go module, one to a line. Go finds
such a module only by a tag with the folder's name, so each gets
`<folder>/vX.Y.Z` on the commit of the release. A module with versions of its
own does not belong there: this job gives it the version of the repository.

The version also has to be one that Go can find, for the module at the root and
for each of these: from 2.0.0 on, the module's path ends in the major version,
such as `/v2`. The job stops otherwise, because a released version cannot be
changed afterwards.

A public repository's Go modules are then fetched from `proxy.golang.org` and
installed, as anybody would. The job `served` fails when the proxy does not
have the release, or has another commit under that version. It cannot undo a
release; it says at once what the next user would find out.

It releases from the default branch alone: a run for another ref fails. To read the
version, hold the files to it and see what a release would make, call
`reusable-version.yml` with the same inputs. That one may only read, so
`contents: read` is all it is granted. The outputs `version` and `made`
say which version it is and whether this run has made it. A release made with the workflow's token starts no other
workflow, so a repository that builds archives on a published release keeps
`release.yml` and publishes by hand.

### Images with a version of their own

A repository that holds several images can give each its own version, held in
its Dockerfile as a build argument, `ARG MY_RELEASE=v1.2.3`. Three things
go together.

**Every image is built, searched and tested.** `docker-bake.hcl` lists each image as a
target of the group `default`. Build makes each, Vuln searches it, and Integration runs its
test. Two inputs say what is particular to the repository:

| Stage | `with` |
| --- | --- |
| Lint and Build | `version-arg: MY_RELEASE` |
| Integration | `test-script: "{image}/test/contract_test.sh"` |

`test-script` names a Bash script in the repository, with `{image}` for the name of the
image. It gets the reference of the image in `IMAGE`. An image without its script fails. A
caller that names no script gets a warning for each image, because that it can be built and
has no known hole says nothing about whether it works.

A repository with a `ci-container.yml` gives both to `reusable-container.yml`, with its
group as `bake-target`.

A Dockerfile that holds `MY_RELEASE` and is no image of the group fails the
gate, so a new image cannot be left out of the Bake file unnoticed. An empty
default, as in `ARG MY_RELEASE=""`, holds no version: a test's stand-in image
takes the argument that way and is left alone.

**A changed Dockerfile raises its version.** On a pull request a Dockerfile that changed and
kept its version, or went back, fails. Lint does that with `version-arg`. In a
`ci-container.yml` it is a job beside `lint` and `docs`, waiting for nothing:

```yaml
  image-version:
    uses: Get-Sybers/BalrogsGate/.github/workflows/reusable-image-version.yml@vX.Y.Z
    permissions:
      contents: read
    with:
      version-arg: MY_RELEASE
```

It judges the Dockerfile alone. A change to a file the image only copies does
not ask for a new version.

**One image is released at a time**, by the workflow of the next section.

### A private repository

GitHub bills each job of a private repository as a full minute at least. The
lint and docs tiers are eleven short jobs, and the plan, the verdict and `all_green`
are three more: fourteen minutes for about two of work, on every run. So
`templates/private-ci.yml` calls `reusable-checks.yml`, which runs every check of
the two tiers in one job. That job and `all_green` come to about three.

- **The checks are the same.** `.github/scripts/one-job.rb` writes that workflow
  from the tiers, word for word, and a test holds it to them. It takes the inputs
  of both.
- **Every check reports**, whichever failed before it. GitHub shows one job for
  all of them, so what went wrong is in the steps of its log.
- **No schedule** starts a run, because nobody would have asked for it. Add one
  where that is wanted.
- **The gate always runs.** The template has no plan to leave it out. Where the
  gate is long, call `reusable-changes.yml` and the verdict as the other templates
  do: the two jobs are worth it there.

A public repository pays nothing for its jobs. It calls [the stages](#the-stages),
which show each result under its own name.

### A repository with a CI of its own

A repository may call BalrogsGate only to release, or only to raise its pins,
and keep a CI of its own. The lint tier is then not there to notice an old pin
or a security policy that leads nowhere, so its CI gets both checks as jobs, and
its `all_green` waits for them:

```yaml
  balrogsgate:
    uses: Get-Sybers/BalrogsGate/.github/workflows/reusable-latest-release.yml@vX.Y.Z
    permissions:
      contents: read

  openssf:
    uses: Get-Sybers/BalrogsGate/.github/workflows/reusable-openssf.yml@vX.Y.Z
    permissions:
      contents: read
```

### Images and LXC templates

Copy `templates/release-image.yml`, or `templates/release-template.yml` for a
repository of LXC templates, as `.github/workflows/release.yml`. Both call the
same workflow, which takes one image or one template to a run. It is started by
hand from the default branch, and there is nothing else to say: the version
stands in the repository.

| Input | Meaning |
| --- | --- |
| `image` | A target of the Bake file. It is published as `ghcr.io/<owner>/<repository>/<image>` |
| `template` | A folder below `templates/`, in place of `image`. It is baked with the repository's own `playbooks/bake-template.yml` and published the same way |
| `version-arg` | For an image, the build argument that holds its version in its Dockerfile. A template's is `lxc_template_version` in its manifest |
| `platforms` | Platforms an image is built and scanned for, `linux/amd64,linux/arm64` unless given |
| `latest` | Moves the tag `latest` to the released version too. Hand an input of your own on as `${{ inputs.latest == true }}`: it is empty on a pull request, and GitHub refuses an empty value here |

**The owner of the repository is asked for every release, and nobody else can
answer.** No input turns that off. `run-name` in the caller names each run after
what it releases, so that the owner can tell several requests apart.

- *In a public repository* GitHub asks, in the environment `release`, once the image is
  built and scanned. What was built waits a week for the answer. Create the environment
  before the first release, exactly so, or the workflow stops:

  | Setting | Value |
  | --- | --- |
  | Required reviewers | The owner of the repository and nobody else |
  | Prevent self-review | Off, or the owner could not answer for a release they started |
  | Allow administrators to bypass | Off |
  | Deployment branches and tags | **Selected branches and tags**: the default branch and nothing else |

- *In a private repository on a personal plan* GitHub has no required
  reviewers. The caller adds the trigger `issue_comment` and the job `owner`, as in
  `templates/release-template.yml`, which calls `reusable-release-ask.yml` with
  `issues: write`. A run that is started opens an issue that asks the owner, and ends. The owner's comment `approve`
  starts the release of exactly that commit; `reject` closes the request. A
  comment of anybody else's, or with any other text, does nothing.

GitHub knows accounts, not people: whoever holds a token of the owner's with
the right to review deployments or to comment on issues can answer in the
owner's name. Give automation a token without **Deployments: write** and
**Issues: write**, and it can start a release but not approve one.

The caller is checked on every pull request that changes it. The first job
reads the list the caller offers, and stops if an entry has no version, if a
template or an image of the repository is missing from the list, or if somebody
beside the owner could approve. It releases nothing.

A version that is published already is refused before the owner is asked, and
again right before the version is given. A registry that gives no clear answer
stops the release, and so does a CRITICAL or HIGH hole for which there is a fix.
In a template that rule holds for Debian's packages, which the bake has to
bring up to date. A hole in a finished program of somebody else's is closed by
their next release alone, so the run's summary lists it and goes on. The list
of what is in a template is attached to its image.

## Verification checklist

These show that the settings of *your* repository work. What a gate refuses, and that nothing
behind it starts, is shown by the [test cases in BalrogsFurnace](testing.md#a-test-case-is-a-branch).
Steps 1 and 4 are for a `ci-<stack>.yml`: the others have no plan.

1. Open a documentation-only PR. Expected: lint and docs pass, the technology gate is
   skipped and `all_green` passes.
2. Open a PR. Expected: each stage starts only after the one in front of it has passed, and
   finds what is in the repository.
3. Open a PR that fails lint. Expected: nothing behind it starts and `all_green`
   fails.
4. On a throwaway branch, give the technology gate `if: false` and change a
   file it depends on. Expected: `verdict` names the gate as skipped and
   `all_green` fails. Close the PR without merging it.
5. In a public repository, open a fork PR. Expected: it waits for approval and
   has a read-only token.
6. `update.yml` only:
   - Start the workflow by hand from a branch other than the default one.
     Expected: the job that opens the pull request is refused the environment
     before any of its steps runs.
   - Start it by hand from the default branch. Expected: one pull request,
     opened or refreshed, whose one commit GitHub shows as verified and whose
     checks start by themselves.
7. Staged releases only:
   - As an authorized tag creator, push a `v*` tag off `main`. Expected: the
     push succeeds, but the staged workflow fails its ancestry check. The tag
     ruleset restricts who can create tags, not which commits they reference.
   - Make staging fail. Expected: production does not run.
   - Try to deploy to production without approval. Expected: it is blocked by
     the configured environment or deployment-target protection.
8. Then add `all_green` to the ruleset `protect main`.
