# How BalrogsGate is tested

BalrogsGate is tested in two places. Its own CI asks whether each part does what it says.
[BalrogsFurnace](https://github.com/Get-Sybers/BalrogsFurnace) asks what a repository that
calls BalrogsGate gets.

| | BalrogsGate's own CI | BalrogsFurnace |
| --- | --- | --- |
| What it is | The scripts in `tests/`, the Molecule scenarios, and each gate run on a stand-in | An ordinary repository: hello, world, in every language that has a gate |
| What it runs | The commit of the pull request | `main` of BalrogsGate, or [a branch](#trying-a-branch-before-it-is-merged) |
| When | On every pull request, and on `main` | When BalrogsGate has a new release, and when somebody asks for it |
| It passes when | It is green | The clean repository is green, and each mistake is refused by the right gate |

## In BalrogsFurnace

Its [`ci.yml`](https://github.com/Get-Sybers/BalrogsFurnace/blob/main/.github/workflows/ci.yml)
is what any repository would have. It starts from `templates/ci.yml` and puts the technology
gates behind the linting:

```text
screen ─> lint ─> go, ansible, shell, image ─> all_green
```

It differs from other callers in one thing: it names BalrogsGate at `main` and not at a
release, because it is there to find a fault before the release. So it switches off
`latest-release`.

### A test case is a branch

`main` of BalrogsFurnace has no mistake in it and has to be green. Each branch
`case/<gate>-<mistake>` is `main` with one mistake, as somebody would make it. **A case that is
red has passed**, if three things are so:

1. The gate in the name of the branch has failed.
2. No gate behind that one has started.
3. The log of that gate gives the reason that the case names in its commit message.

A case that is green, or red somewhere else, shows a fault of BalrogsGate.

| Gate | The mistakes there is a case for |
| --- | --- |
| `screen` | A key among the settings, an action that is not pinned, a mandatory file that is gone, a collection from Ansible Galaxy |
| `lint` | A link that leads nowhere, Go without gofmt, a `go.sum` or a `requirements.yml` that is missing, an image from `latest`, a shell variable without quotes, a command that no document names, a hook that asks for the rights of root |
| `go`, `ansible`, `shell`, `image` | One each: a test that fails |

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
  --body "The gate in the name of the branch has to refuse this."
```

- **Close the pull request and keep the branch.** A case is never merged, and a draft cannot
  be. The branch is the test: the next run takes it again.
- **Write a result as a comment.** An edit of the title or the description starts the run
  again, on a closed pull request too.
- **A pull request tests the case merged with `main`, and the play tests the branch as it is.** A case in
  conflict with `main` does not run as a pull request at all. Rebase it.

### What starts them for a release

The token of a run reaches its own repository alone, so a release here cannot start anything there with it.
[`cases.yml`](../.github/workflows/cases.yml) of BalrogsGate has a token for that, and for that alone:

| | |
| --- | --- |
| Token | Fine-grained, of the owner, for the repository BalrogsFurnace alone, with **Actions: read and write**. It runs out after 90 days |
| Kept as | `BALROGSGATE_STARTS_FURNACE_CASES`, a secret of the environment `furnace-cases` of BalrogsGate. Never a secret of the whole repository: a workflow on any branch could read that |
| Environment | **Selected branches and tags**: the tags `v*` and nothing else. No required reviewer, for the release was the owner's step |
| Who may make such a tag | The owner alone, and nobody may move or delete one: `tags-creation.json` and `tags.json` in `.github/rulesets/` |
| Given to | One job without a checkout and without an action |

GitHub has no smaller permission that can start a run. Whoever has the token can also cancel and delete the runs of
BalrogsFurnace, and approve one that waits. It changes no code and no setting, and reaches no other repository. If it is lost,
delete it: the cases can still be started by hand. When it has run out, the job of the next release fails and
says so; make a new one, put it in its place, and start the job again with
`gh workflow run cases.yml --repo Get-Sybers/BalrogsGate --ref vX.Y.Z`.

### Trying a branch before it is merged

A change of a gate can be tried there while its pull request in BalrogsGate is open. `uses:`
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

Start from `origin/case/<gate>-<mistake>` in place of `origin/main` to see what the branch
makes of a mistake. Close the pull request and delete the branch afterwards.

### Adding a case

A gate that refuses something new gets a case, and so does a fault that a caller has found.

1. Branch from `main` as `case/<gate>-<mistake>`. The gate is the first one that has to refuse it.
2. Make one mistake, in one commit. With two, the second could hide that the first is let through.
3. Make up every key and password. The repository is public.
4. End the commit message with `Refused-because:` and what the log of the gate says, such as
   `Refused-because: go.sum is missing`. Take words that a run without the mistake does not show.
5. Push the branch and run the cases.

### Keeping it harmless

Its cases are broken on purpose and everybody can read them, so nothing may depend on it:

- **BalrogsFurnace holds no secret** and has no runner of its own.
- **BalrogsGate takes nothing from it.** No workflow here checks it out or reads a result of it.
- **It starts its own cases**, with the play from BalrogsGate and the token that GitHub makes for each run. That token ends with
  the job. It may start, cancel and delete the runs of BalrogsFurnace and read its code, and it cannot change the code.
- **Its settings are [those of every public repository](caller-implementation.md#required-settings-in-every-calling-repository).**
  The one that counts most is the approval for pull requests from outside: without it a
  stranger's code runs there unasked.

## In BalrogsGate itself

`.github/workflows/ci.yml` has the same shape as a caller's, and runs each gate it can on
something of its own, so a change to one is run by the pull request that makes it:

| Job | Runs | On |
| --- | --- | --- |
| `gate-screen`, `gate-lint` | The gates of `templates/ci.yml`, in their order | The whole repository with its stand-ins |
| `lint-tier`, `checks`, `docs` | The two fast tiers, apart and as the one job of a private repository | The whole repository |
| `molecule` | `make molecule`: every scenario of every role | The fixture of each scenario |
| `test` | The conform gate, `make test` | The scripts in `tests/` |
| `ansible` | The Ansible gate with every part of it | The stand-in collection under `tests/collections/`; ansible-lint covers the whole repository |
| `collection` | The Ansible gate | The collection `get_sybers.merge` |
| `go`, `version`, `release-go` | The Go gate; the version release and the GoReleaser release, both without publishing | The stand-in module under `tests/gomodule/` |
| `image`, `image-version` | The container gate; the version rule | The stand-in images under `tests/images/` |
| `shell` | The shell gate | The scripts of BalrogsGate |
| `links` | The link check, which writes no report on a pull request | The documents |

No scenario runs its role twice. A second run proves a deployment, and nothing here deploys.

What cannot run on a pull request runs in a script instead. `tests/controller-run.rb` runs
`reusable-release.yml` and `reusable-rules.yml` from their first step to their last with a
stand-in for GitHub, and `tests/update-run.rb` does so for `reusable-update.yml`. No reusable
workflow is left that nothing runs: `tests/changes.rb` holds BalrogsGate to that.

On your own machine:

| Command | Needs |
| --- | --- |
| `make lint` | Go and shellcheck |
| `make test` | Ruby, Go, Git, Bash, `jq`, `yq`, the pinned Ansible and Docker. Without Docker the one test that needs a registry says that it did not run |
| `make molecule` | Linux, the pinned Ansible and Molecule, Go, `sudo`, `gh` and a token in `CI_GITHUB_TOKEN`. It makes the account `balrogsgate-lint` on the machine. On a Mac, leave it to CI |
| `make conform` | All of that, for all three |

The pinned versions are in `requirements.txt` and `test-requirements.txt` of
`ansible_collections/get_sybers/pre_commit/`.

## Which one to use

| You have | Do |
| --- | --- |
| Changed anything | Open the pull request: BalrogsGate's own CI runs all of it |
| Changed what a gate refuses, or the order of the gates | Try the branch in BalrogsFurnace as well, and add or change its case |
| Merged, and are about to release | Run the cases: they call the very `main` that is released |

## What neither one shows

- **A private repository.** Both are public. The one job for private repositories runs here,
  but GitHub bills and restricts a private repository in its own way.
- **A language without a gate of its own**, such as Swift or Python. Its repository runs
  `make conform`, and BalrogsFurnace has no greeting in it yet.
- **Every script in `tests/` as a case.** The scripts stay here until a case shows the same.
