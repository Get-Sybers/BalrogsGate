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

The first six are [the stages](#the-seven-stages) of a change, and new repositories call these. The tiers below them are for
the callers that have not moved yet.

| Tier | Reusable workflow | Jobs, in order | Caller template |
| --- | --- | --- | --- |
| Screen | `reusable-gate-screen.yml` | Secrets in the whole history, mandatory files, pins, the title of the pull request, the policy of the repository | `ci.yml` |
| Lint | `reusable-gate-lint.yml` | Find the languages -> lint each folder of one in a job of its own, driven by Ansible | `ci.yml` |
| Build | `reusable-gate-build.yml` | Find what there is to make -> every Go module on every platform and as a release, every collection, every image | `ci.yml`, `vuln.yml` |
| Unit | `reusable-gate-unit.yml` | Find what has unit tests -> Go on every platform, collections in every environment of tox-ansible, bats | `ci.yml` |
| Vuln | `reusable-gate-vuln.yml` | Take the images from Build -> govulncheck over every module, Trivy over every image | `ci.yml`, `vuln.yml` |
| Integration | `reusable-gate-integration.yml` | Take the images from Build -> Molecule, the integration environments of tox-ansible, the own test of every image | `ci.yml` |
| Beside | `reusable-fuzz.yml` | Every fuzz test of every Go module, for a while -> an issue for each that breaks. It blocks nothing | A job in `ci.yml`: [fuzz tests](caller-implementation.md#fuzz-tests) |
| Plan | `reusable-changes.yml` | Plan whether the technology gate is needed | All `ci-*.yml` |
| 1 Lint | `reusable-lint.yml` | Structure, hooks (prek) and that [the common ones](#the-hooks-that-every-repository-runs) are there, [Ansible from GitHub alone](#ansible-comes-from-github), secrets (gitleaks over the history of the commit), comment budget (scc), PR title; run in parallel | All `ci-*.yml` |
| 1 Lint | `reusable-latest-release.yml` | Every pin of BalrogsGate names its latest release, and Dependabot looks for the next one | The lint tier calls it. A job in the CI of a repository [without that tier](caller-implementation.md#a-repository-with-a-ci-of-its-own) |
| 1 Lint | `reusable-openssf.yml` | A security policy by which a vulnerability can be reported, private reports switched on, the OpenSSF scan in place | The lint tier calls it. A job in the CI of a repository [without that tier](caller-implementation.md#a-repository-with-a-ci-of-its-own) |
| 1 Lint and docs | `reusable-checks.yml` | Every check of the two tiers in one job, for a [private repository](caller-implementation.md#a-private-repository) | `private-ci.yml` |
| 1 Docs | `reusable-docs.yml` | Markdown (markdownlint-cli2 at the caller's pin), offline links and anchors (lychee), spelling (typos), [documents that keep up](#documents-that-keep-up) with the files; run in parallel | All `ci-*.yml` |
| 2 Go | `reusable-go.yml` | per module, natively: structure, gofmt, `go vet`, `go mod tidy -diff`, golangci-lint at the caller's pin -> Build, Unit and Vuln for Go alone | `ci-go.yml` |
| 2 Shell | `reusable-shell.yml` | `make conform` (shfmt, shellcheck, bats) | `ci-shell.yml` |
| 2 Ansible | `reusable-ansible.yml` | caller-pinned ansible-lint over the repository, then in the collection's directory: pins, changelog -> tox-ansible sanity matrix from `tox-ansible.ini` -> Build, Unit and Integration for this collection alone | `ci-ansible.yml` |
| 2 Container | `reusable-container.yml` | find the images of the caller's Bake target or group -> hadolint -> Build, Vuln and Integration for these images alone | `ci-container.yml` |
| 2 Container | `reusable-image-version.yml` | On a pull request, a changed Dockerfile that holds its image's version has to raise it | A job in `ci.yml`: [images with a version of their own](caller-implementation.md#images-with-a-version-of-their-own) |
| 2 Other | `reusable-conform.yml` | install the Python and the collections the caller names -> `make conform` on chosen runners: stacks without a gate of their own (Swift, PowerShell, Python...), and the rules that are one repository's alone | `ci-conform.yml` |
| Verdict | `reusable-all-green.yml` | Hold every job to what the plan asked of it; the caller's `all_green` passes the result on | All `ci-*.yml` |
| Beside | `reusable-tested.yml` | Name each changed file that no CI job runs; fails on one and blocks nothing | BalrogsGate's own `ci.yml`; a caller [adds the job](caller-implementation.md#naming-what-ci-cannot-run) |
| Release | `reusable-release.yml` | lint -> test -> build once -> `staging` -> `production` | `release.yml` |
| Release | `reusable-go-archives.yml` | For a release the tag ancestry check -> goreleaser builds -> checksums verified. It may only read | `release-go.yml`, through the next one |
| Release | `reusable-release-go.yml` | Take the archives of the one above -> checksums verified again -> build-provenance attestation -> upload of what was attested | `release-go.yml` |
| Release | `reusable-release-image.yml` | a container image or an LXC template: refuse what may not be released -> build and scan, with no right to write -> ask the owner, whom nobody can stand in for -> publish the scanned digest with its version, a signature, a provenance attestation and a Git tag | `release-image.yml`, `release-template.yml` |
| Release | `reusable-release-ask.yml` | For a private repository: ask its owner in an issue, and say there what became of the release | `release-template.yml` |
| Release | `reusable-version.yml` | Read the newest version section of the changelog -> hold the named files to it -> say what a release would make. It may only read | `release-version.yml` |
| Release | `reusable-release-version.yml` | Read the version with the one above -> tag and release it on the default branch unless its tag is there | `release-version.yml`, or a [`release` job](caller-implementation.md#releasing-the-version-the-changelog-names) in a `ci-*.yml` |
| Schedule | `reusable-links.yml` | Nightly external links into one report issue | `links.yml` |
| Schedule | `reusable-update.yml` | Weekly: find what can be raised (`prek update --cooldown-days 7`, an optional repository command) -> open or refresh one signed PR with the owner's token | `update.yml` |
| Schedule | `reusable-rules.yml` | Nightly: the default branch requires `all_green`, and each rule file is the ruleset in force | `rules.yml` |
| Schedule | (inline) | OpenSSF Scorecard; must run in the repository's own workflow | `scorecard.yml` |

The Ansible caller and staged release template opt into the versioned
[Ansible deployment controller](caller-implementation.md#ansible-deployment-controller).
The controller runs with read-only permissions and does not change lint,
`all_green`, artifact promotion, or deployment approvals.

## The seven stages

Every check asks one question, and the question says in which stage it stands:

| Stage | Its question | What belongs in it |
| --- | --- | --- |
| Screen | May this change come in at all? | Secrets, mandatory files, pins, the title |
| Lint | Is it written correctly? | All linters, the documents, the changelog |
| Build | Can it be made? | Go modules, Ansible collections, images |
| Unit | Does each part work alone? | The unit tests of Go, Ansible and shell |
| Vuln | Does it contain known vulnerabilities? | govulncheck, Trivy |
| Integration | Do the parts work together? | Molecule, the integration tests of a collection, the own test of an image |
| Release | Can others use this version? | The version and its notes, what only a release needs, publishing |

```text
Screen ─> Lint ─> Build ─> Unit ─> Vuln ─> Integration ─> all_green
```

### The boundaries

- **A check stands in one stage**, the one whose question it answers.
- **A stage starts once the one in front of it has passed.** A stage is a workflow, and the order stands in the caller,
  with `needs`, and nowhere else. A repository puts in a stage of its own by naming it under `needs` of what has to wait
  for it.
- **What one stage has made, no other makes again.** Build keeps each image for a day, and Vuln and Integration take it
  up. So Build has to stand in front of them.
- **Each stage finds what it has to do by itself**, by the files that are here. No caller names a language, and there is no
  plan: `ci.yml` is the same in every repository, and every stage runs for every change. What lies below `testdata/`,
  `vendor/`, `third_party/` or `node_modules/` is not the repository's own.
- **A check is shown as stage / technology / task**, such as `Unit / Go / gomodule on macos-15`. A stage with nothing to do
  says so in the same way: `Vuln / Repository / nothing here to search`.

`tests/lint/stages.rb` holds BalrogsGate and its templates to all of this. What each stage does with what it finds:

| Technology | Found by | Build | Unit | Vuln | Integration |
| --- | --- | --- | --- | --- | --- |
| Go | `go.mod` | On every platform; what `go generate` writes is current; once as Go's proxy would serve it, with every set of build tags and for every other platform | `go test` on every platform | govulncheck | |
| Ansible | `galaxy.yml` | The archive of the collection | tox-ansible, where there is a `tests/unit` | | Molecule, where there are scenarios; tox-ansible, where there is a `tests/integration` |
| Container | `docker-bake.hcl` | Every image of the group `default`, for `linux/amd64` | | Trivy: critical and high, where a fix is out | The script that `test-script` names |
| Shell | `*.bats` | | bats | | |

### When they run

| When | What |
| --- | --- |
| A pull request | Screen to Integration. The last one is the last thing before a merge |
| A merge | Nothing. The ruleset of the default branch takes only a branch that is up to date with it, so what is on it has passed as it is |
| A release, by hand | Screen to Integration on what is released, and then Release |
| A schedule | Build and Vuln, because new vulnerabilities become known while the code stands still. What looks at the world and not at a change: external links, pins, rules, the OpenSSF scan |

An edit of a title or a text starts nothing. The check of the title reads the title as it is now, so whoever has put it right
starts that check again.

### The collections and the stages

What drives a stage with Ansible stands in the collection of its moment: `get_sybers.pre_commit` for Screen and Lint,
`get_sybers.pull_request` for Build, Unit and Vuln, `get_sybers.merge` for Integration and `get_sybers.release` for Release.
So far that is Lint. The steps of the other stages stand in their workflows, and
[roles are to take their place](https://github.com/Get-Sybers/BalrogsGate/issues/68) without a change of the boundaries.

### How Ansible drives the linting

`reusable-gate-lint.yml` checks out two plays of `get_sybers.pre_commit` from the very
commit of BalrogsGate that the workflow is of. A caller installs nothing and has no
second pin to raise.

1. **`find_languages`** reads the tracked files with the role `pre_commit_find`, and names
   every folder of every language. Each gets a job of its own.
2. **`lint_repository`** lints in each of these jobs the one folder that it is for. The role
   of its language installs what lints it, at the version that the repository or
   BalrogsGate pins, and runs every check, in a clone of the checkout. Without
   `LINT_ONLY` the play lints all of them side by side, for a run on your own machine.

| Role | Finds | Has to be there as well | Lints |
| --- | --- | --- | --- |
| `pre_commit_common` | Every repository | Nothing | The hooks that Screen has not run, those for workflows and Markdown among them, links, spelling, [documents that keep up](#documents-that-keep-up) and [say what is](#documents-that-say-what-is), [the changelog](#the-changelog), [comments](#comments), [tracking markers](#tracking-markers), [checksums of Python packages](#python-packages-come-with-a-checksum) and digests of the images that workflows run in |
| `pre_commit_go` | `go.mod` | `go.sum`, unless the module requires nothing; `.golangci.yml` in the module's folder, in one above it or under `.github/`; golangci-lint's version among the hooks | Structure, gofmt, `go vet`, `go mod tidy`, golangci-lint |
| `pre_commit_ansible` | `galaxy.yml` | `ansible.cfg` and a `test-requirements.txt` or `requirements.txt`, beside it or at the root, [with checksums](#python-packages-come-with-a-checksum); `requirements.yml` beside it; ansible-lint's version among the hooks | ansible-lint, and where their files are there the pins, the changelog and sanity. Every file of the repository is linted once, however many collections are in it |
| `pre_commit_container` | `Dockerfile` and `Containerfile`, also with a name before or behind | Nothing | hadolint, [the digest of every image from outside](#images-come-with-a-digest), the version of a changed image |

- **The roles follow the Ansible standards**, in every collection. `tests/lint/ansible-standards.rb`
  holds each role, play and scenario to them where ansible-lint cannot. What differs here:

  | The standards | BalrogsGate | Why |
  | --- | --- | --- |
  | Collections from Ansible Galaxy or Git | From GitHub alone | [Ansible comes from GitHub](#ansible-comes-from-github) |
  | A second run of each scenario | One run | A second run proves a deployment, and nothing here deploys |
  | Scenarios in Podman | On the machine that runs CI | The lint roles make an account there, and the scenarios prove what that account cannot do |
  | `molecule/default/` in each role | `extensions/molecule/<role>_default/` and `_negative/` | A collection keeps its scenarios there |
  | Task names as `<role>-<stage>`, in lower case | `<stage>`, then the description with a capital | The production profile of ansible-lint asks for it |
  | `ansible_managed` in `ansible.cfg` | A variable of the inventory | ansible-core has deprecated the setting |

  These are for BalrogsGate alone. A role that installs or configures something is tested in
  Podman and run twice, as the standards say.
- **Nothing runs with more rights than it needs.** Hooks, packages, toolchains and
  linters are code that the repository chooses, so they run as an account of their own,
  `balrogsgate-lint`. It cannot become root, reads neither the checkout nor the
  environment of the run, where the token is, and changes neither the tools nor the
  reports. Root only makes that account and its folder. The runner's own account does
  the downloads, each held to a checksum or to the record of who built it, and writes
  the reports.
- **What `prek` downloads needs a checksum.** `prek` fetches what a hook is written in,
  such as `uv` or Node.js, by itself. The gate makes it refuse a file without a checksum.
  That checksum comes from the server of the file, so it is no pin.
- **A language that is only half there fails**, and every file that is missing is
  named. Without any `go.mod` a `go.sum` says that Go is here, and without any
  `galaxy.yml` an `ansible.cfg` says so of Ansible.
- **All checks report**, whichever failed. The last step of the job shows what each
  one said, the failed ones last.
- **A new language is a role and a row.** The role is named `pre_commit_<language>`,
  and the row stands in the table of `pre_commit_find`. No workflow and no other role changes.
- **No role starts a shell.** A role runs a linter as a row of its table, and a test
  holds the row to the flags of the step in the workflows above. Four checks need no
  linter: the comment budget, the documents, the changelog, the version of an image and the structure of a
  Go module. Their roles work them out with tasks and templates. The older workflows make the
  same four in Bash, and both are held to the same faults.

### The older workflows

`reusable-go.yml`, `reusable-ansible.yml` and `reusable-container.yml` are for a repository that has not moved to
`templates/ci.yml`. Each lints one technology, and then calls the stages behind Lint for it alone. They stay until the last
caller has moved.

## The order of the callers that have not moved

The templates `ci-<stack>.yml` have two tiers and one gate for their technology, and a plan that can leave the gate out.

```text
changes ─┐
lint ────┼─> <technology gate> ─> verdict ─> all_green
docs ────┘
```

- `lint` and `docs` run first and on every event; they are fast and cover
  every file. No plan leaves `docs` out: a documentation-only change still
  has its Markdown, links and spelling checked.
- The technology gate needs `changes`, `lint` and `docs`. It starts only after
  lint and docs pass, and it runs unless `changes` said in so many words that
  it is not needed (`run` is `false`). A plan that gave no answer runs it.
- Inside each gate, fast checks run before slow ones (see the catalogue).
- `verdict` needs every job, runs `if: always()` and calls
  `reusable-all-green.yml`, which holds each job to what the plan asked of it.
  A job has to have succeeded. `skipped` is accepted only for a job the caller
  lists in `not-needed`, and the templates list the gate there only when the
  plan said `false`. A job that ran although the plan said it is not needed
  fails too, and so does a result that cannot be read. Each job that is wrong
  is named in an error.
- `all_green` needs `verdict`, runs `if: always()` and passes only when the
  verdict succeeded. It is the one status check the ruleset requires, so
  adding a job never changes the ruleset: add it to `verdict`'s `needs`. A
  job left out of that list is not judged at all.
- `tested` stands beside the others. It needs `changes` alone and nothing
  needs it. It fails when a pull request changes a file that no CI job runs,
  and names each with the reason. It does not block: CI has no means to run
  those files, so a required check could never be met by a change to one. It
  keeps a pull request from looking tested where it is not. A red `tested` is
  work to do: say on the pull request how those files were proven, or give
  them a test CI can run. Do not require it in a ruleset.
- Releases repeat the order: lint, test and build, then promotion through
  `staging` and `production`.

## Running only when needed

This is for the callers with a plan. The stages have none.

Required workflows have no `paths` filters on their triggers, because GitHub
leaves a required check pending when a filtered workflow does not start.
Instead, `reusable-changes.yml` decides inside the run:

- **Pull requests** compare the merge commit with its base; **pushes** compare
  the pushed range. Renames count on both sides.
- **Default scope:** any changed file outside documentation runs the gate.
  Documentation is Markdown, reStructuredText, AsciiDoc, `docs/`, `doc/`,
  licence and authorship files, link-checker, markdownlint and typos config,
  `CODEOWNERS` and issue templates. Lint and docs still run for documentation.
- **Set aside:** `not-needed` lists globs for files the gate does not depend
  on and that are not documentation: tool configuration the lint and docs
  tiers read on every event, and files nothing runs. It is the only way,
  beside documentation, that a changed file leaves the gate out.
- **Explicit scope:** `paths` lists shell globs where `*` also matches `/`
  (`*.go`, `scripts/*`). `ci-go.yml` sets an explicit scope. The container
  template includes all files by default because documentation can be part of
  the build context; narrow it only when files are excluded from every target.
  The shell, Ansible and conform templates keep the default scope. List every
  input of a narrowed gate, such as `go:embed` assets.
- **Every file has a rule.** "Not needed" is never the answer given by
  default. With `paths` set, each tracked file has to be placed by `paths`, by
  `not-needed` or as documentation. The plan fails on one that is not and
  names it, on every event and whether or not the change touches it: a file
  no rule places is one somebody has to decide about, in the caller. A changed
  file that is gone from the tree runs the gate.
- **A plan has to decide.** The plan job fails when it ends without having
  said `true` or `false`.
- **What CI cannot run:** `not-run` lists, one to a line, a glob and then the
  reason: a play that needs a live machine, a script only a release runs. A
  gate that runs proves nothing about such a file. On a pull request the plan
  hands `tested` the changed ones, and with them any changed workflow that
  does not start on a pull request, which it finds by reading the workflow. A
  reusable workflow is run when a workflow calls it, which only the caller
  knows: list the ones no job calls. The gate still runs for a `not-run` file,
  and with `paths` set `not-run` gives the file its rule.
- **Always run:** changes to `.github/workflows/` or `.github/actions/`,
  schedules, manual runs, merge queues, the first commit, and an unknown base.
- Superseded PR runs are cancelled; runs on `main` are not.

## The hooks that every repository runs

A caller's `.pre-commit-config.yaml` names its linters and their versions, and
the lint tier runs what it finds there. So that none is dropped unnoticed, the
tier first holds the file to a common set and names each hook that is missing.
BalrogsGate's own [`.pre-commit-config.yaml`](../.github/.pre-commit-config.yaml)
carries the set and is the file to copy it from; its CI runs every hook on
BalrogsGate itself.

| What they look at | Hooks |
| --- | --- |
| Files | `check-added-large-files`, `check-case-conflict`, `check-executables-have-shebangs`, `check-illegal-windows-names`, `check-json`, `check-merge-conflict`, `check-shebang-scripts-are-executable`, `check-symlinks`, `check-toml`, `check-vcs-permalinks`, `destroyed-symlinks`, `end-of-file-fixer`, `fix-byte-order-marker`, `mixed-line-ending`, `trailing-whitespace` |
| Style | `editorconfig-checker`, `yamllint`, `markdownlint-cli2`, `shellcheck`, `shfmt` |
| Secrets | `gitleaks`, `detect-private-key` |
| Workflows | `actionlint`, `zizmor`, `pinact`, `check-github-workflows`, `check-dependabot` |

A hook that finds none of its files passes at once, so a repository without
shell scripts carries `shellcheck` as well. What a repository runs beside the
set, such as golangci-lint or ansible-lint, it adds itself. `common-hooks: false`
turns the check off.

## Ansible comes from GitHub

Every Ansible collection and role comes from its GitHub repository, and none from
Ansible Galaxy. The lint tier holds every repository to it, and nothing turns the
check off. It reads two things:

- **The lists:** `requirements.yml`, a Molecule scenario's `collections.yml` and the
  list inside an `execution-environment.yml`, wherever they are. Each entry names
  a repository on `https://github.com/` and a full commit, with its release as a comment.
  A tag fails, because it can be moved, and so do a Galaxy name, another host, a branch and a
  range of versions. The releases of BalrogsGate alone are named by their tag, `vX.Y.Z`:
  nobody can move it, and the `uses:` lines of a caller name the same one.
- **The commands:** `ansible-galaxy collection install` and `collection verify` carry
  `--offline`, and `role install` carries `--no-deps` and a list. Without the flag,
  `ansible-galaxy` fetches from Galaxy whatever a list forgets. The check reads
  workflows, scripts, Makefiles, plays and the fenced blocks of Markdown. A
  message in a play, which has a `<placeholder>` where a command has a path, is left alone.

```yaml
collections:
  - name: https://github.com/ansible-collections/community.docker.git
    type: git
    version: ade613b433b4511d918141ad926b88b5c623a207 # 5.4.2
  # A dependency of community.docker. The collection's own name ends in `_v1`.
  - name: https://github.com/ansible-collections/community.library_inventory_filtering.git
    type: git
    version: 5f70dd8678885157cb186e8b64382a30cab3e12f # 1.1.5
roles:
  - name: docker
    src: git+https://github.com/geerlingguy/ansible-role-docker.git
    version: 92e41f60f8c7e61892f90ad9a1d473336a25947b # 7.4.1
```

A list names what its collections depend on as well. `--offline` finds what is
missing and fails with its name. The commit of a release is what
`git ls-remote <repository> 'refs/tags/<release>*'` says, and the line with `^{}` counts where
there is one. In a collection, `scripts/upgrade_pins.py` writes both.

BalrogsGate's own workflows install the same way. The jobs of `reusable-ansible.yml`
also keep `galaxy.ansible.com` out of reach, so that a tool that would ask it by
itself fails there.

### Comments

A comment gives a reason that the code cannot. None restates the code, and none explains
what a document explains. The lint gate refuses what can be counted:

- more than three comment lines in a row, in Go, Swift, shell, YAML, Ruby, Python,
  Dockerfiles and Makefiles. An instruction to a tool, such as `# shellcheck`, does not count;
- a banner, such as `# ---- tests`;
- a file, or a repository, of which too large a share is comments.

`comment-block`, `comment-budget` and `comment-budget-total` set the limits. The rule is
slopMop's.

### Tracking markers

What is left to do stands in an issue or in the changelog, where it is tracked, and in no file.
The lint gate refuses `TODO`, `FIXME`, `XXX` and `HACK` in the same code, and in every document
but a changelog. A name that has such a word in it is none, as in `context.TODO()` or
`TODO_LIST`, and neither is one in a code span. A file with the line `// Code generated ... DO NOT EDIT.`
is not read, because a program has written it. `tracking-markers: false` switches the check off.
The rule is slopMop's.

### Images come with a digest

An image is named by its digest behind its tag, as in `debian:trixie-slim@sha256:<digest>`,
because a tag can be given to another one. The lint gate reads what a Dockerfile builds on,
copies from and mounts, with the defaults of its variables put in, what a workflow
runs in, and what its steps start with `docker run`, `pull` or `create`. A stage of the same
file, `scratch`, what a Bake file makes and what the job builds itself need none. The line
`# syntax=` fetches a program that runs at every build: leave it out, and Docker takes the
syntax that it has.

Dependabot raises a digest where it stands behind `FROM`. What
`reusable-release-image.yml` itself builds with is in `pins/release-images/Dockerfile`.

Keep nothing below `.github/` that Dependabot has to raise, but for the workflows: GitHub
refuses its pull request there (`The request contains invalid or unauthorized changes`), and
the pin stays at its version for good. That goes for Dockerfiles, lists and modules alike.

### Python packages come with a checksum

pip installs nothing without one, in whatever list it stands: `--require-hashes` holds
for the lists of BalrogsGate and for those of a caller. It builds nothing either, because
a build fetches more packages, and nobody checks those: a package that has no wheel is
named in the list with `--no-binary`. The lint gate reads every `*requirements*.txt` of a
repository, and every `.txt` in a folder `requirements/`. A short list that another one is compiled from needs no checksums, and a package
that Git takes from a full commit needs none either.

The environments of tox-ansible are made the same way. By itself it takes `ansible-core`
from a branch that moves and its tools at their newest, and `ansible-test` installs more
by version alone. The role `pre_commit_environments` has a list for each supported
`ansible-core` instead, and gives it to tox. Sanity tests run without an index: every
package is fetched once and checked, and pip then finds nothing else. The weekly update
writes these lists. A `tox-ansible.ini` that asks for another `ansible-core` is told so.

What the plugins of a collection need is its own to list, in `requirements.txt` or
`test-requirements.txt`, and what a collection needs of others in `requirements.yml`.

## The latest release

A caller runs what the release it pins holds, so a pin that falls behind keeps
old rules and old faults. The lint tier's `latest-release` job asks GitHub for
the latest release of BalrogsGate and holds every `uses:` line of the caller to
it. A pin behind it is a warning while the release is younger than
`latest-release-grace-days` (default 3), and fails after that; a branch or a
commit is no release and fails at once. The job also reads the caller's
`.github/dependabot.yml`: the `github-actions` ecosystem has to cover `/`, and a
cooldown there has to exclude BalrogsGate. `latest-release: false` turns the job
off, for a trial of an unreleased commit.

## OpenSSF practices

The [OpenSSF](https://openssf.org/) says what a project does to be trusted. The
lint tier's `openssf` job holds every repository to what its files and settings
can show:

- **`SECURITY.md` works.** It speaks of vulnerabilities, says in figures by when
  a report is answered, and in a public repository links the form for a private
  report. `templates/SECURITY.md` is one to copy.
- **The form is switched on.** GitHub leaves private vulnerability reports off,
  and then only the owner reaches the page the policy links.
- **The OpenSSF scan runs** in a public repository: `templates/scorecard.yml`.
  It cannot be a reusable workflow, because Scorecard checks the workflow that
  runs it before it publishes a result. What it finds is under *Security, Code
  scanning*.
- **The scan sees every file.** It reads GitHub's archive of the repository
  unless it is given `file_mode: git`, as in the template. An archive lacks what
  `.gitattributes` marks `export-ignore`. With `.github/` marked, the scan finds
  no policy and reports nothing about any workflow, and does not say why. The
  scan cannot clone a repository with SHA-256 objects, such as BalrogsGate: that
  one has to keep everything in its archive.

`openssf: false` turns the job off.

## A connection that drops

GitHub, Go's proxy and the registries each fail for a moment now and then, and no
check may turn red for that. Whatever a workflow fetches is
tried again: a download five times, an installation three times, the build of an
image or the bake of a template once more. The second build of an image starts at
the step that failed, and the second bake from nothing. A job that
checks a repository out has at least ten minutes, because a checkout tries three
times and waits up to 135 seconds for each connection. `tests/unit/retries.rb` holds
every workflow to this.

A runner that cannot reach GitHub at all fails its job all the same. **Re-run
failed jobs** starts them on another one.

## Documents that keep up

A document goes out of date in silence: something is added and no document names it, or it is
renamed and the document names the old one. The docs tier and the lint gate hold the documents
to the files. Nobody has to write a list: what there is, is found by its own files.

| Has to be named in a document | Found by |
| --- | --- |
| A reusable workflow | A file in `.github/workflows/` with `workflow_call` |
| A role of a collection | A folder in `roles/` beside a `galaxy.yml` |
| A command of a Go module | A folder in `cmd/` beside a `go.mod` |
| A page of the documentation | A file right in `docs/` |

- **Named** means that the name stands there as a whole word. What lies in the folder of the
  role or command itself does not count, and neither does the page itself: nobody finds those
  without the name.
- **What a pull request deletes or renames** may not be named any more, in no document. Its
  path counts, and its name alone where that is no plain word and nothing else here has it.
- **A changelog is left alone**, because it tells of what was there. So is what lies below
  `testdata/`, `vendor/`, `third_party/` or `node_modules/`.

`current: false` turns the check off. It knows names and not meaning: that a sentence is still
true is for whoever reviews the change.

## Documents that say what is

A document describes what the repository does now. What is to come stands in an issue, and
what was done in the changelog. The lint gate reads every `README.md`, the pages right in
`docs/` and `AGENTS.md`, and refuses:

- a word of a plan or of a status: `will`, `roadmap`, `TBD`, `WIP`, `not yet`, `coming soon`,
  `planned`, `in progress`, `future work`, and `to be added`, `to be done` or `to be decided`,
  in capitals or not;
- a tick box, such as `- [ ]`.

A fenced block and a code span are left alone, and so is what lies below `testdata/`,
`vendor/`, `third_party/` or `node_modules/`. The check knows words and not meaning: it refuses
`will` wherever it stands, and a sentence that needs the word says it another way.
`plan-wording: false` switches the check off. The rule is slopMop's.

## The changelog

The lint gate holds every `CHANGELOG.md` to the form that [a release reads](caller-implementation.md#releasing-the-version-the-changelog-names):

- `## [Unreleased]` is the first section, and there is one. It may be empty.
- Its entries stand under Added, Changed, Deprecated, Removed, Fixed or Security, each once and none of them empty.
- Below it stand the versions as `## [X.Y.Z] - YYYY-MM-DD`, the newest first and each once. `[YANKED]` may follow.
- The newest version has notes, for its release takes them from there.

To release, rename `## [Unreleased]` to the version and put a new, empty one above it. What is in older versions is not
read. A changelog that `antsibull-changelog` writes is checked by that instead. `changelog: false` switches the check off.

## Comment budget

The lint tier's `comments` job keeps comments in proportion to code. scc counts
every file's comment and code lines (docstrings count as comments); a file is
over budget when comments exceed `comment-budget` per cent (default 40) of its
comment and code lines, and the repository is over budget when all files
together exceed `comment-budget-total` (default 25). Files with fewer than
`comment-budget-min-lines` (default 50) comment and code lines are not judged
alone but still count towards the total. Prose and data formats (Markdown,
reStructuredText, AsciiDoc, plain text, licences, CSV, JSON, SVG) have nothing
to budget and are left out.

scc honours `.gitignore`, `.ignore` and `.sccignore`, and skips generated
(`do not edit`) and minified files. Exempt a file only by listing it in
`.sccignore` with a comment saying why; set `comment-budget: 0` to turn the
check off. An over-budget file is fixed by deleting comments that restate the
code, moving design notes into `docs/`, or splitting the file.

## Conventions

- Every action is pinned to a full commit SHA with a `# vX.Y.Z` comment. No check
  runs one from outside Get-Sybers and GitHub. Where a workflow does, its owner
  has allowed that one commit, never a wildcard: see
  [Actions from elsewhere](caller-implementation.md#actions-from-elsewhere).
- Tools (gitleaks, lychee, typos, shellcheck, shfmt, bats, hadolint, trivy, scc,
  goreleaser) are installed from release archives checked against a SHA-256 pinned
  in the reusable workflow.
  golangci-lint comes from its release, too. Its version is the caller's, so
  instead of a checksum the workflow holds the archive to GitHub's record of who
  built it: the project's own release workflow, for the very tag that is pinned.
  Releases since v2.10 have that record. A release refuses a module that asks for
  a newer minor version of Go than it was built with, so golangci-lint is raised
  first. govulncheck has no release archive: it is built from
  `pins/third_party/govulncheck`, whose `go.sum` holds every module, and only that step
  allows an automatic download of a Go toolchain. It asks for the list of known
  vulnerabilities at every run. Build,
  test and release commands use the Go version installed by setup-go. The Go
  gate runs the Go toolchain natively, as DX_DFIR's checks do: it needs no
  `Makefile` or `go.work`. Every tracked `go.mod` outside `testdata/`,
  `vendor/` and `third_party/` is a module; each is linted, built and tested in
  its own directory with `GOWORK=off`, on the Go version its `go.mod` names.
- A check starts from what an earlier run left in GitHub's cache of the
  calling repository: hook environments, Python packages, collections, and Go's
  modules and builds. The jobs of the pipeline
  save it themselves; no job is there to fill a cache. A key names what its
  cache holds, so another version of a tool, of Go or of a requirement makes a
  new one. GitHub gives a cache to the later runs of the pull request that
  saved it, and to every pull request where the pipeline saved it on the
  default branch: a caller that never runs there begins each pull request with
  nothing. With the stages nothing runs there but `vuln.yml` on its schedule, so
  the first run of a pull request takes longer than the ones behind it. Whoever
  can open a pull request can read a cache, so no secret goes
  into one. Three things start from nothing: a Go module as a release, which
  stands for somebody else, the build of every image, and whatever is released.
- The Go gate holds each module to the Go standard's structure: the module
  path is `github.com/<owner>/<repository>`, as GitHub has it or all in lower
  case, then the module's directory, and the major version from `/v2` on, as Go
  wants it; no `replace` and no `exclude`, which count in the module alone and
  for nobody who requires it; no requirement on a commit of the same owner that
  is no release; no assertion library is required directly; no exported name
  starts with `Get`; no file is kept twice inside the module's directory,
  except under `testdata/`, `vendor/` and `third_party/`, where two golden
  files may well be equal, and except for the `go.sum` of modules with the same
  dependencies. A stray `package main` and a package without tests are backlog:
  reported, and failing nothing. Where a module has a `go:generate` directive
  the gate runs it and fails when a file changes. A caller
  [asks for more](caller-implementation.md#what-the-go-gate-can-be-asked-for)
  through inputs, which reach the steps as data and are checked for their
  shape in the gate's first job.
- Build also proves that a release of a Go module could be fetched, before there is one.
  Its check `<module> as a release` lets `go` make the module from the commit under test, as
  Go's proxy does once a tag is there, and builds every package and command of
  it from an empty folder outside the checkout. That finds what the checkout
  hides: a symbolic link, a file below a folder called `vendor`, a file name Go
  refuses, a header from outside the module's folder, more than 500 MiB. Each
  requirement has to come from `proxy.golang.org`, without `direct`. The
  version is a made-up one, and no request for the module leaves the runner, so
  nothing unmerged is published and forks and private repositories are proven
  alike.
- The Go release workflow verifies the tag is reachable from `origin/main`
  before running GoReleaser and requires an explicitly configured SHA-256
  `checksums.txt` manifest (enabled and unsplit). GoReleaser builds in a job that
  may only read, and publishes nothing. The next job takes the files that the
  manifest names, holds them to it once more, attests them and uploads them only then,
  so nothing is on a release without its attestation. The first half is
  `reusable-go-archives.yml`, which a pull request can call to prove the archives
  before the merge. Prek is installed
  from PyPI with hash-locked wheels for its supported platforms; source
  distributions are not accepted.
- A job that can be skipped carries no name expression. GitHub lists a skipped
  matrix job under its name as written, so `Sanity (${{ matrix.env.name }})`
  would be how a job that did not run is shown. Such a job has no name of its
  own: one that runs is listed after its matrix values, as in
  `sanity (sanity-py3.13-2.21, 3.13)`, and a skipped one as `sanity`. In the stages a
  job waits for `find` alone, and `find` always gives it something to do. So it is
  skipped only when `find` has failed, and may be named after its technology and task.
- A job the caller asked for is never skipped for want of work. `reusable-ansible.yml`
  fails in its first job when `integration` or `molecule` is on and there is none, and a
  stage that is told a `technology` fails when nothing of it is here.
- What is not checked is written in the caller. The Ansible gate runs every
  part of the standard layout unless the caller switches one off by name, and
  it refuses to leave out a part that the collection has.
- **What the token of a run may do stands in the file.** A workflow takes every
  permission away at the top, and each job names its own, a timeout, and
  `persist-credentials: false` for its checkout.
- **What checks and what writes are two jobs.** One that may write runs nothing of the
  repository's and has none of its files: it takes what the job before it has made. So
  code that a dependency or a hook brings along finds no right worth stealing. A
  workflow that only checks is one of its own, and its caller grants `contents: read`
  alone. `tests/lint/rights.rb` holds every workflow and template to both rules, and
  names the four jobs that cannot follow the second one, each with its reason.
- **What one job hands to another is a single file, as it is.** It is uploaded with
  `archive: false` and has the name of the artifact. Several files go into a tar first. A
  zip would be unpacked by code of `actions/download-artifact` that Node.js has deprecated,
  and every job that takes one would say so in its log.
- The tools that a runner installs are pinned in BalrogsGate's workflows by
  version and checksum. `.github/tool-pins.yml` lists where their releases are,
  and `tools.yml` fails every week that one is behind. The role
  `get_sybers.pull_request.compare_pins` does both the comparison and, in a clone,
  the raise. Dependabot raises the actions.
- A deprecation warning is not hidden: it says what is about to stop working. What BalrogsGate
  installs warns of none, and `tests/unit/deprecations.rb` holds it to that. Where no release
  leaves the old way out yet, the package that warns is held below the version that does,
  with its reason, and the test fails once the reason is gone. One hold is in force:
  `cryptography` below 51, because `ansible-core` still imports DSA keys. When DSA is removed,
  Ansible's own SSH agent would switch itself off without a word. A caller holds it there
  in its own lists.
- Linter versions come from the repository's `.pre-commit-config.yaml`; BalrogsGate
  pins only the runner-side tools. ansible-lint comes from the list of the collection's
  toolchain, where it has a checksum. Callers keep that file and every other tool
  configuration in `.github/` or at the root (`.github/` wins); see
  [Files in the calling repository](caller-implementation.md#files-in-the-calling-repository). The docs tier runs the caller's
  `markdownlint-cli2` hook, so the lint tier skips it by default
  (`skip-hooks: no-commit-to-branch,markdownlint-cli2`); a caller that sets
  `skip-hooks` keeps `markdownlint-cli2` in its list.
- Container callers describe their images in a `docker-bake.hcl`. The gate takes
  a target or a group, and every target of a group is an image: the list of a
  repository's images lives in that file alone. hadolint reads
  `.hadolint.yaml` from `.github/` or the root. Builds start without a cache,
  so the scan judges the base image and the packages of the day. The gate
  holds `contents: read` and nothing else, on every event.
- Images and LXC templates are released by one workflow, started by hand, one
  to a run. A template is published as an image too, so only the building
  differs. The first job refuses what may not be released before anything is
  built and before anybody is asked: a pull request, another branch than the
  default one, a version that is published already, and a Git tag that is on
  another commit. **The owner of the repository is asked, every time, and
  nobody else can answer**, before anything is published. In a public
  repository GitHub asks, in the environment `release`, once the image is built
  and scanned, and the first job stops unless the owner is its one reviewer and
  administrators cannot skip the question. A private repository on a personal
  plan has no required reviewers: there the run opens an issue that asks the
  owner and ends, and the owner's comment starts the run that builds and
  releases. A repeated run asks again.
- **What builds an image cannot publish one.** The second job runs the repository's own
  code and may only read. It leaves the image in a file of the run, in no registry, and
  scans it there: for an image, each platform that was asked for and none beyond them; for a
  template, Debian's packages, after making sure that the scan found them. The last job
  holds every right, and it checks nothing out, builds nothing, runs nothing of the
  repository's and starts no container. It holds the file to the digest that was scanned and
  publishes that very digest under its version, with a Git tag `<name>/vX.Y.Z`, and in a
  public repository with a signature and a provenance attestation. The file is kept for a
  week, and so long the question waits.
- An image's version stands in its Dockerfile and a template's in its
  manifest. It is raised in the pull request that changes the image, published
  once and never overwritten. `latest` moves only where the caller asks for it.

## Differences from the handbook

| Handbook | BalrogsGate | Reason |
| --- | --- | --- |
| Reusable workflows in public `get-sybers/.github`, called `@main` | Public BalrogsGate; private and public callers pin an immutable `vX.Y.Z` release tag | Callers opt into upgrades through reviewed PRs. |
| Lint and technology gate run in parallel | Technology gate `needs` lint and docs, and `changes` says whether it runs | Lint-first hierarchy; the gate runs only when relevant files change |
| Markdown and offline links in the lint tier | A separate docs tier (`reusable-docs.yml`) adds spelling; the lint tier adds a comment budget | Documentation and comment volume are checked on their own terms |
| `lychee-action`, `trivy-action`, cosign and syft | Checksum-pinned binaries; BuildKit SBOM and provenance plus a GitHub attestation | The list of allowed actions admits Get-Sybers and GitHub, and anything else by its commit alone |
| Trivy SARIF upload | Table gate only | Code scanning upload requires it to be enabled per repository |
| Weekly update PR opened through a bot GitHub App | A fine-grained token of the owner, in an environment only the default branch may use | The App's key could not be brought to where the secret is set, and the workflow that needed it never ran |

## Sources in the fleet

| Source | Pattern adopted |
| --- | --- |
| devops-handbook `repository/template/10x-github-*` | Thin callers, `must-have` inputs, `all_green`, schedules |
| LXC `ci.yml`, `links.yml`, `update.yml` | prek lint job, change planning, checksum-pinned lychee, report issue, the update PR opened with an environment-held token by a job that runs no outside code, ansible-test cache key |
| proxmaxxing, FGNW | Collection gate order, immutable `v*` tag ruleset |
| slopMop `ci.yml`, `release.yml` | `make conform` first, platform matrix, checksum-verified artifact promotion |
| DX_DFIR `checks.yml` | Native Go checks (gofmt, `go vet`, build, test) in the module directory, no Makefile |
| gopinfo and the other Go tools, `ci.yml` and `scripts/` | Build-tag sets, other platforms with cgo off, the `go generate` check, the structural lint, and the release of a version once its changelog section is on `main` |
| GoDFIR-toolz `build-container.yml`, `version-gate.yml` | An image's own version in its Dockerfile, raised by the pull request that changes it, published once by hand under an environment |

## Adopting

1. Apply the repository settings in the [caller implementation guide](caller-implementation.md).
   Add the handbook's mandatory files (`repository/template/000-git` plus the
   stack template). Shell and other stacks also need a `Makefile` with
   `conform`; Go needs only its `go.mod` files and `.golangci.yml`.
2. Copy `templates/ci.yml` with [the stages](caller-implementation.md#the-stages), and pin an exact
   release tag.
3. Pilot it with [the checklist](caller-implementation.md#verification-checklist): a pull request that
   passes, and one that fails lint, behind which nothing may start. Then require `all_green` and an
   up-to-date branch in the ruleset.
4. Add `vuln.yml`, `links.yml`, `update.yml`, `rules.yml` and `scorecard.yml`; add a release
   template if the repository ships something.

BalrogsGate tests itself with the same shape, and
[BalrogsFurnace](https://github.com/Get-Sybers/BalrogsFurnace) shows it from the side of a
caller: see [How BalrogsGate is tested](testing.md).
