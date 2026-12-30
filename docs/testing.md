# How BalrogsGate is tested

BalrogsGate is tested in two places. Its own CI asks whether each part does what it says.
[BalrogsFurnace](https://github.com/Get-Sybers/BalrogsFurnace) asks what a repository that
calls BalrogsGate gets.

| | BalrogsGate's own CI | BalrogsFurnace |
| --- | --- | --- |
| What it is | The tests in `tests/`, the Molecule scenarios, and each stage run on a stand-in | An ordinary repository: hello, world, in every technology that a stage knows |
| What it runs | The commit of the pull request | `main` of BalrogsGate, or [a branch](#trying-a-branch-before-it-is-merged) |
| When | On every pull request, and before a release | When BalrogsGate has a new release, and when somebody asks for it |
| It passes when | It is green | The clean repository is green, and each mistake is refused by the right stage |

## In BalrogsFurnace

Its [`ci.yml`](https://github.com/Get-Sybers/BalrogsFurnace/blob/main/.github/workflows/ci.yml)
is what any repository would have: `templates/ci.yml` with [the seven stages](ci-workflow-standard.md#the-seven-stages),
of which a pull request runs the first six.

```text
Screen ─> Lint ─> Build ─> Unit ─> Vuln ─> Integration ─> all_green
```

It differs from other callers in one thing: it names BalrogsGate at `main` and not at a
release, because it is there to find a fault before the release. So it switches off
`latest-release`.

### A test case is a branch

`main` of BalrogsFurnace has no mistake in it and has to be green. Each branch
`case/<stage>-<mistake>` is `main` with one mistake, as somebody would make it. **A case that is
red has passed**, if three things are so:

1. The stage in the name of the branch has failed.
2. No stage behind that one has started.
3. The log of that stage gives the reason that the case names in its commit message.

A case that is green, or red somewhere else, shows a fault of BalrogsGate.

| Stage | The mistakes there is a case for |
| --- | --- |
| `screen` | A key among the settings, an action that is not pinned, a mandatory file that is gone, a collection from Ansible Galaxy |
| `lint` | A link that leads nowhere, Go without gofmt, a `go.sum` or a `requirements.yml` that is missing, an image from `latest`, a shell variable without quotes, a command that no document names, a changelog that a release could not read, a hook that asks for the rights of root, a comment of four lines, a marker of work that is left, a README that tells of a plan |
| `build` | Go that does not compile on Windows |
| `unit` | A test that fails, in Go and in the shell |
| `vuln` | A Go module and a base image with a known vulnerability |
| `integration` | A collection and an image that can be made and do not do what they are for |

### Running the cases

[`cases.yml`](https://github.com/Get-Sybers/BalrogsFurnace/blob/main/.github/workflows/cases.yml)
of BalrogsFurnace runs all of them, and a clean `main` with them. A new release of BalrogsGate
[starts it](#what-starts-them-for-a-release), and nothing does at a set time. Before a release, start it by hand:

```bash
gh workflow run cases.yml --repo Get-Sybers/BalrogsFurnace
```

It takes the play `get_sybers.merge.check_cases` from `main` of BalrogsGate and runs it there. The
play starts `ci.yml` on each branch, waits, and holds every run to the three points above. **It is green
when every case is red as it has to be.** When it is red, it names the case, what is wrong with it, and
its run:

```text
case/lint-link: the gate lint has let it through; all_green did not fail
```

The runs of the cases stay red in the list of BalrogsFurnace. That is what they are for.

One case alone is run by a draft pull request from its branch, which also shows what the author of a
mistake gets to see:

```bash
gh pr create --repo Get-Sybers/BalrogsFurnace --draft --base main \
  --head case/lint-link --title "test: case/lint-link" \
  --body "The stage in the name of the branch has to refuse this."
```

- **Close the pull request and keep the branch.** A case is never merged, and a draft cannot
  be. The branch is the test: the next run takes it again.
- **A pull request tests the case merged with `main`, and the play tests the branch as it is.** A case in
  conflict with `main` does not run as a pull request at all. Rebase it.

### What starts them for a release

The action that [releases a version](secure-release.md#how-balrogsgate-is-released) starts
[`cases.yml`](../.github/workflows/cases.yml) of BalrogsGate, and that starts them. If it fails, the release is not affected: start the cases by hand as above, or the job again with
`gh workflow run cases.yml --repo Get-Sybers/BalrogsGate --ref vX.Y.Z`.

### Trying a branch before it is merged

A change of a stage can be tried there while its pull request in BalrogsGate is open. `uses:`
takes no variable, so the branch is written into `ci.yml`, in a branch of BalrogsFurnace:

```bash
git clone https://github.com/Get-Sybers/BalrogsFurnace.git
cd BalrogsFurnace
git switch --no-track -c try/my-branch origin/main
perl -pi -e 's|(BalrogsGate/.*\.yml)\@main|$1\@my-branch|' .github/workflows/ci.yml
git commit -am "ci: try my-branch of BalrogsGate"
git push -u origin try/my-branch
gh pr create --draft --base main --title "ci: try my-branch of BalrogsGate" \
  --body "Has to be green."
```

Start from `origin/case/<stage>-<mistake>` in place of `origin/main` to see what the branch
makes of a mistake. Close the pull request and delete the branch afterwards.

### Adding a case

A check that refuses something new gets a case, and so does a fault that a caller has found.

1. Branch from `main` as `case/<stage>-<mistake>`. The stage is the first one that has to refuse it.
2. Make one mistake, in one commit. With two, the second could hide that the first is let through.
3. Make up every key and password. The repository is public.
4. End the commit message with `Refused-because:` and what the log of the stage says, such as
   `Refused-because: go.sum is missing`. Take words that a run without the mistake does not show.
5. Push the branch and run the cases.

### Keeping it harmless

Its cases are broken on purpose and everybody can read them, so nothing may depend on it:

- **BalrogsFurnace holds no secret** and has no runner of its own.
- **BalrogsGate takes nothing from it.** No workflow here checks it out or reads a result of it.
- **It starts its own cases**, with the play from BalrogsGate.
- **Its settings are [those of every public repository](caller-implementation.md#required-settings-in-every-calling-repository).**
  The one that counts most is the approval for pull requests from outside: without it a
  stranger's code runs there unasked.

## In BalrogsGate itself

[`ci.yml`](../.github/workflows/ci.yml) has the same stages, and each finds the four collections and the stand-ins under
`tests/`: a Go module, a collection and two images. What BalrogsGate is made of itself, workflows, no stage knows. So
three of them have a second job, which runs the tests of that stage:

| Shown as | Runs | Asks |
| --- | --- | --- |
| `Lint / Workflows / rules` | `make lint`: `tests/lint/` | Does every workflow, template and role keep to the rules, and every check to its stage? |
| `Unit / Workflows / steps` | `make unit`: `tests/unit/` | Does each step of a workflow work alone, with stand-ins for all around it? |
| `Vuln / Workflows`, `Ruby` and `Python / CodeQL` | `codeql.yml` | Does anything that comes in from outside get to where it could do harm? |
| `Integration / Workflows / whole runs` | `make integration`: `tests/integration/` | Do whole runs work, with the real Ansible and a real registry? |

`tests/integration/controller-run.rb` runs `reusable-release.yml` and `reusable-rules.yml` from their first step to their last
with a stand-in for GitHub, and `tests/integration/update-run.rb` does so for `reusable-update.yml`. No reusable workflow is
left that nothing runs: `tests/lint/stages.rb` holds BalrogsGate to that.

**What only a release needs runs at a release**, once every stage has passed: `.github/workflows/release-checks.yml` calls the
workflows for repositories that have not moved to the stages, and the two that release. To run all of it without publishing
anything, start the action **Release** without `publish`, from any branch.

No scenario runs its role twice. A second run proves a deployment, and nothing here deploys.

**The steps run with the tools of GitHub's runner, wherever they run.** Another `yq` or `jq` may answer otherwise, and then
a test proves nothing. On the runner its own tools count. Anywhere else `make unit` and `make integration` first run the
play `get_sybers.pre_commit.install_tools`. It reads from
[GitHub's list](https://github.com/actions/runner-images/blob/main/images/ubuntu/Ubuntu2404-Readme.md) which versions the
runner has at the moment, and puts what the machine has not into `.cache/tools`. The log says with which versions the tests ran.

On your own machine:

| Command | Needs |
| --- | --- |
| `make lint` | Ruby and Git |
| `make unit` | Ruby, Go, Git, Bash and the pinned Ansible |
| `make integration` | The same, and Docker. Without Docker the one test that needs a registry says that it did not run |
| `make molecule` | Linux, the pinned Ansible and Molecule, Go, `sudo`, `gh` and a token in `CI_GITHUB_TOKEN`. It makes the account `balrogsgate-lint` on the machine. On a Mac, leave it to CI |
| `make conform` | All of that, for all four |

`prek run --config .github/.pre-commit-config.yaml --all-files` runs the hooks, and
`prek install --config .github/.pre-commit-config.yaml` has Git run them before each commit. `uv tool install prek` installs
[prek](https://prek.j178.dev). The pinned versions of the rest are in `requirements.txt` and `test-requirements.txt` of
`ansible_collections/get_sybers/pre_commit/`.

## Which one to use

| You have | Do |
| --- | --- |
| Changed anything | Open the pull request: BalrogsGate's own CI runs all of it |
| Changed what a gate refuses, or the order of the gates | Try the branch in BalrogsFurnace as well, and add or change its case |
| Changed a workflow for repositories that have not moved | Start **Release** without `publish` from your branch |
| Merged, and are about to release | Run the cases: they call the very `main` that is released |

## What neither one shows

- **A private repository.** Both are public. The one job for private repositories runs here,
  but GitHub bills and restricts a private repository in its own way.
- **A technology that no stage knows**, such as Swift or Python. Its repository runs a target
  of its Makefile in each stage, and BalrogsFurnace has no greeting in it yet.
- **Every file in `tests/` as a case.** The files stay here until a case shows the same.
