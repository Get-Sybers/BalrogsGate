# get_sybers.pull_request

What BalrogsGate decides and checks on a pull request.

| Playbook | Does |
| --- | --- |
| `check_event` | Holds the checkout against the event, and adds it to the inventory. The other plays begin with it |
| `plan_gate` | Decides whether the technology gate has to run, and writes `run` and `untested` to an output file of the step |
| `compare_pins` | Holds the tools that a repository pins against their latest releases, and raises them when it is told to |

| Role | Does |
| --- | --- |
| `pull_request_context` | Holds the event, the commit and its parents against Git, and adds the candidate to the inventory |
| `pull_request_plan` | Decides from the changed files |
| `pull_request_pins` | Compares, and raises, one pin after the other |

`inventory/` takes every input from the environment that the workflow sets, and a workflow names it with `-i`. No inventory
of the pull request is read.

`pull_request_context` holds what it is given against Git and adds the candidate to the inventory in memory. These variables
stand for it from then on, in `get_sybers.merge` and `get_sybers.release` as well, and each role takes them up in its own
`defaults/`:

| Variable | Meaning |
| --- | --- |
| `pull_request_source` | Absolute path of the checkout |
| `pull_request_event` | The name of the event |
| `pull_request_ref` | The full ref of the event |
| `pull_request_sha` | The full commit of the event |
| `pull_request_base` | The commit that it is compared with, or nothing |
| `pull_request_secrets` | What the encrypted file holds, never on a pull request |

## Installing it

The collections of BalrogsGate are released together, and one entry installs them all:

```yaml
collections:
  - name: git+https://github.com/Get-Sybers/BalrogsGate.git#/ansible_collections/get_sybers/
    type: git
    version: vX.Y.Z
```

`ansible-galaxy collection install --offline -r requirements.yml` installs them. From then on
the name is all that counts: a playbook imports `get_sybers.pull_request.plan_gate`, and a
play takes a role by `get_sybers.pull_request.<role>`.
