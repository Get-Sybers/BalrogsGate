# get_sybers.pull_request

What BalrogsGate decides and checks on a pull request.

| Playbook | Does |
| --- | --- |
| `plan` | Decides whether the technology gate has to run, and writes `run` and `untested` to an output file of the step |
| `tool_pins` | Holds the tools that a repository pins against their latest releases, and raises them when it is told to |

| Role | Does |
| --- | --- |
| `pull_request_context` | Holds the event, the commit and its parents against Git, and adds the candidate to the inventory |
| `pull_request_plan` | Decides from the changed files |
| `pull_request_pins` | Compares, and raises, one pin after the other |

The workflow hands over the checkout in `CI_SOURCE`, with what GitHub says of the event, its ref and commit, and the
parents of a pull request. `get_sybers.pull_request.pull_request_context` holds all of it against Git and adds the
candidate to an inventory in memory, which the other roles use. No inventory of the pull request is read.

## Installing it

The collections of BalrogsGate are released together, and one entry installs them all:

```yaml
collections:
  - name: git+https://github.com/Get-Sybers/BalrogsGate.git#/ansible_collections/get_sybers/
    type: git
    version: vX.Y.Z
```

`ansible-galaxy collection install --offline -r requirements.yml` installs them. From then on
the name is all that counts: a playbook imports `get_sybers.pull_request.plan`, and a
play takes a role by `get_sybers.pull_request.<role>`.
