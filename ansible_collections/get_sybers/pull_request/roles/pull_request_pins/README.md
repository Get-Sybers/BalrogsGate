# pull_request_pins

Hold pinned tools against their latest releases, and raise them on demand.

It works on a checkout:

```bash
ansible-playbook -i localhost, get_sybers.pull_request.compare_pins -e pull_request_pins_root=$PWD
ansible-playbook -i localhost, get_sybers.pull_request.compare_pins -e pull_request_pins_root=$PWD -e pull_request_pins_raise=true
```

The first command changes nothing and fails when a pin is behind. The second one writes the latest releases into the files.

A pin is a line such as `SHFMT_VERSION: "3.15.0"`, and often a second one with
the SHA-256 of the file that is downloaded. `.github/tool-pins.yml` lists them:

| Key | What it says |
| --- | --- |
| `files` | Where to look, for all pins or for one: paths with `*`, from the root of the checkout |
| `version` | The key of the line that holds the version |
| `checksum` | The key of the line that holds the SHA-256 |
| `github` | The repository whose releases count, as owner/name |
| `tag` | The form of its tags, `v{version}` unless it says otherwise |
| `asset` | The file of a release that `checksum` belongs to, with `{version}` in its name |
| `archive` | `true` where `checksum` belongs to the source archive that GitHub makes of the tag |
| `pypi` | The Python package, in place of `github` |
| `python` | The Python it has to run on, as in `3.13` |
| `requirement` | The requirement whose `--hash` lines are written anew, as in `prek==$PREK_VERSION` |

The highest version counts that is a plain version, no draft and no pre-release, and at least
`pull_request_pins_min_age_days` old.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `pull_request_pins_root` | path | Required | Absolute path of the checkout. |
| `pull_request_pins_list` | str | `.github/tool-pins.yml` | The file that lists the pins, as seen from the checkout. |
| `pull_request_pins_min_age_days` | int | `7` | How many days old a release has to be before it counts. |
| `pull_request_pins_raise` | bool | `false` | Write the latest releases into the files. |
| `pull_request_pins_token` | str | Empty | A token for GitHub's API. The inventory supplies it. |
| `pull_request_pins_github_api` | str | `https://api.github.com` | The address of GitHub's REST API. |
| `pull_request_pins_github` | str | `https://github.com` | The address of the site that serves the source archives. |
| `pull_request_pins_pypi` | str | `https://pypi.org` | The address of the Python package index. |
| `pull_request_pins_delay` | int | `5` | Seconds before a request that failed is made again. |
| `pull_request_pins_owner` | str | The user of the run | Owner of an archive that is downloaded to work out its checksum. |
| `pull_request_pins_group` | str | The group of that user | Group of that archive. |

## Contract

| | |
| --- | --- |
| Outcome | Every pin is at its latest release, or a failure that names each that is behind. |
| Fails for | A pin that is behind and is not raised, a tool that is pinned in two versions, a release without the file or without a checksum, and a source that does not answer. |
| Idempotent | Yes: once raised, a pin is not written again. |
| Dry run | Asks for the releases, and says which files it would change. |
| Rollback | `git checkout` of the files that it has written. |
| Privileges | None. |
| Dependencies | None. |

`molecule test --all` runs its scenarios.
