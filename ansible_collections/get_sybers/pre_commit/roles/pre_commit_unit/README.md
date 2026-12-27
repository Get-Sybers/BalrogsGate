# pre_commit_unit

Give a host its own clone of a repository to lint.

What the lint roles share, and what each of them declares as its dependency. The role itself makes the folders of a
host and clones the checkout at its commit. The lint roles use its other task files, each with the variable of a loop:

| File | In | Does |
| --- | --- | --- |
| `account.yml` | | Makes the account that lints, and its folder |
| `check.yml` | `pre_commit_unit_check` | Runs one linter, writes a report, and goes on after a failure |
| `judge.yml` | `pre_commit_unit_finding` | Reports what a role has found out by itself, and goes on after a problem |
| `tool.yml` | `pre_commit_unit_tool` | Downloads a release, held to its checksum, and puts its program on the path |
| `download.yml`, `program.yml` | `pre_commit_unit_tool` | The two halves of `tool.yml` |
| `verdict.yml` | | Fails the host when a check has failed |

A linter runs without the token of the run. No module runs one, so `check.yml` is the one place that runs a command
for it. What needs no linter is worked out by the role itself, in a template of its own, and no role starts a shell.

## Which account runs what

| Account | Runs | Because |
| --- | --- | --- |
| root | The tasks of `account.yml` that make the account and its folder | Nobody else can |
| The user of the run | The downloads, each held to a checksum or to the record of who built it, and the reports | What a repository brings along must not change them |
| `pre_commit_unit_account` | Every check, and whatever installs or asks what a repository names: its hooks, packages, collections and toolchains | That is code of the repository's choice |

The account cannot log in or become root. It writes in its own folder alone, reads neither the checkout nor the
environment of the run, of which it is told only the variables that `pre_commit_unit_passed_on` names. What the machine tells
every account in `/etc/environment` it sees as well. A role that adds a task for
something of the repository's gives it `become: true`, `become_user: "{{ pre_commit_unit_account }}"` and an `environment`
that begins with `pre_commit_unit_surroundings`.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `pre_commit_unit_source` | str | `pre_commit_source` | Absolute path of the checkout that is linted. |
| `pre_commit_unit_commit` | str | `pre_commit_commit` | Full commit of the checkout. |
| `pre_commit_unit_work` | str | `pre_commit_work` | Absolute path of a folder to work in. |
| `pre_commit_unit_account` | str | `balrogsgate-lint` | The account that runs what a repository brings along. It is made where it is missing. |
| `pre_commit_unit_account_group` | str | `pre_commit_unit_account` | The group of that account. |
| `pre_commit_unit_account_folder` | str | Below `pre_commit_unit_work` | The folder of that account, the only one that it can write. |
| `pre_commit_unit_home` | str | Below `pre_commit_unit_account_folder` | The home that its programs are told. |
| `pre_commit_unit_cache` | str | Below `pre_commit_unit_account_folder` | What it keeps from one run to the next. |
| `pre_commit_unit_given` | str | Below `pre_commit_unit_work` | The folder of what this host is given to read. |
| `pre_commit_unit_mirror` | str | Below `pre_commit_unit_given` | The copy of the checkout that the account clones. |
| `pre_commit_unit_place` | str | Below `pre_commit_unit_account_folder` | The folder of this host alone. |
| `pre_commit_unit_checkout` | str | Below `pre_commit_unit_place` | Its clone of the checkout. |
| `pre_commit_unit_temp` | str | Below `pre_commit_unit_place` | Its folder for what a check writes. |
| `pre_commit_unit_bin` | str | Below `pre_commit_unit_given` | The folder of the programs, which comes first on the path of a check. |
| `pre_commit_unit_downloads` | str | Below `pre_commit_unit_given` | The folder of the releases that were downloaded. |
| `pre_commit_unit_programs` | str | Below `pre_commit_unit_given` | The folder that they are unpacked into. |
| `pre_commit_unit_reports` | str | Below `pre_commit_unit_work` | The folder of the reports, one to a check. |
| `pre_commit_unit_owner` | str | The user of the run | Owner of the files that are written. |
| `pre_commit_unit_group` | str | The group of that user | Group of the files that are written. |
| `pre_commit_unit_command` | list of str | `[]` | What stands in front of every check, such as `nice`. |
| `pre_commit_unit_check` | dict | Given by a loop | The linter that `check.yml` runs. |
| `pre_commit_unit_finding` | dict | Given by a loop | What `judge.yml` reports. |
| `pre_commit_unit_tool` | dict | Given by a loop | The release that `tool.yml` installs. |
| `pre_commit_unit_passed_on` | list of str | Proxies, certificates, language and GitHub's name of the repository | Variables of the run's environment that the account is told, where they are set. |
| `pre_commit_unit_environment` | dict | The clone, the temporary folder and the path | The environment of every check. |

## Contract

| | |
| --- | --- |
| Outcome | A clone at `pre_commit_unit_checkout`. After a check, a report whose first line is `passed` or `failed`. |
| Fails for | A path that is not absolute, a commit that is not whole, or a release that differs from its checksum. |
| Idempotent | Does not apply: it deploys nothing. |
| Dry run | Names the folders it would make, and clones nothing. |
| Rollback | None is needed: it writes only below `pre_commit_work`, and that folder can be deleted. The account stays, and `userdel balrogsgate-lint` removes it. |
| Privileges | It needs `sudo` to become root for the account and its folder, and to become the account for every check. No other task changes its account. |
| Dependencies | None. |

`molecule test --all` runs its scenarios.
