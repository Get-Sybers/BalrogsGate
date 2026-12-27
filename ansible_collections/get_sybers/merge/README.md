# get_sybers.merge

Holds what guards the default branch to what the repository says of it. The play `compare_rules` reads the rules that GitHub
enforces and fails when the default branch does not require `all_green`, or when a file under `.github/rulesets/` is not
the ruleset of its name on GitHub. It changes nothing: to apply a ruleset is the owner's step.

The play `check_cases` runs the test cases of a repository such as
[BalrogsFurnace](https://github.com/Get-Sybers/BalrogsFurnace): branches with one mistake each, which the gate in the name
of the branch has to refuse. It is run in the repository that has the cases, with the token of that run.

| Role | Does |
| --- | --- |
| `merge_rules` | Reads the rules in force and names every difference |
| `merge_cases` | Starts every case, waits for it, and names each that is not refused as it has to be |

`compare_rules` needs `get_sybers.pull_request`, whose role `pull_request_context` checks the event first.

## Installing it

The collections of BalrogsGate are released together, and one entry installs them all:

```yaml
collections:
  - name: git+https://github.com/Get-Sybers/BalrogsGate.git#/ansible_collections/get_sybers/
    type: git
    version: vX.Y.Z
```

`ansible-galaxy collection install --offline -r requirements.yml` installs them. From then on
the name is all that counts: a playbook imports `get_sybers.merge.compare_rules`, and a
play takes a role by `get_sybers.merge.<role>`.
