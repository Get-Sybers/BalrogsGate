# pre_commit_tools

Give a machine the tools of GitHub's runner, in the versions that the runner has.

The steps of the workflows take some tools from the runner, and `yq` or `jq` in another version may answer otherwise. So a
check that runs anywhere else, such as a test on somebody's own machine, has to have the same. GitHub renews the image of a
runner about every week and keeps a [list of what is in it](https://github.com/actions/runner-images/blob/main/images/ubuntu/Ubuntu2404-Readme.md).
That list says which version counts, and nobody has to write one down.

A tool that the machine has in that version already is taken as it is. Any other one comes from the releases of its project,
is held to the checksum that is published there, and has to state the version itself before it is put on the path. Nothing
of the machine's own is replaced: put `bin` of the folder in front of the `PATH`.

A new tool is a row in `vars/main.yml`, with where its releases are, and a name in `pre_commit_tools_names`.

## Inputs

| Variable | Type | Default | Meaning |
| --- | --- | --- | --- |
| `pre_commit_tools_folder` | path | Required | Absolute path of the folder that gets the tools. Its folder `bin` belongs in front of the `PATH`. |
| `pre_commit_tools_runner` | str | `ubuntu-24.04` | The runner whose versions count, by its label in `runs-on`. |
| `pre_commit_tools_names` | list of str | `jq`, `yq` | The tools, each by the name that GitHub's list and the command line have for it. |
| `pre_commit_tools_lists` | str | GitHub's folder of lists | Address of the folder in which GitHub keeps the list of what is in each image. |
| `pre_commit_tools_github` | str | `https://github.com` | Address of the site that serves the releases. |
| `pre_commit_tools_delay` | int | `5` | Seconds before a request that failed is made again. |
| `pre_commit_tools_owner` | str | The user of the run | Owner of what is installed. |
| `pre_commit_tools_group` | str | The group of that user | Group of what is installed. |

## Contract

| | |
| --- | --- |
| Outcome | With `bin` in front of the `PATH`, each tool has the version that the runner has. |
| Fails for | A list that cannot be read or names no version of a tool, a tool that the role does not know, a release without a checksum for this machine, a download with another checksum, and a program that states another version. |
| Idempotent | Yes: a tool that is there in the right version is not installed again. |
| Dry run | Reads the list and the checksums, and says what it would download. |
| Rollback | Remove the folder. |
| Privileges | None. It never escalates. |
| Dependencies | None. |

`molecule test --all` runs its scenarios.
