# pull_request_pins

Holds pinned tools against their latest releases, and raises them on demand. It
runs on a checkout and needs no inventory.

```bash
ansible-playbook -i localhost, get_sybers.pull_request.tool_pins -e pull_request_pins_root=$PWD
ansible-playbook -i localhost, get_sybers.pull_request.tool_pins -e pull_request_pins_root=$PWD -e pull_request_pins_raise=true
```

The first command changes nothing and fails when a pin is behind. The second one
writes the latest releases into the files.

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

The highest version counts that is a plain version, no draft and no pre-release,
and at least `pull_request_pins_min_age_days` old (7). A tool that is pinned in two
versions, a release without the file or without a checksum, and a source that
does not answer each fail the run. See `meta/argument_specs.yml` for all inputs.
