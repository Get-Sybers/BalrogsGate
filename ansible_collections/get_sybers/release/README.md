# get_sybers.release

Checks what a staged release needs before any privilege is granted. The play `release_preflight` checks the event, the
tag, that the tag is on `main`, and the adapter scripts of the release. It deploys nothing.

| Role | Does |
| --- | --- |
| `release_preflight` | Refuses a release that is not a protected tag of a commit on `main`, or lacks an adapter |

It needs `get_sybers.pull_request`, whose role `pull_request_context` checks the event first.

## Installing it

The collections of BalrogsGate are released together, and one entry installs them all:

```yaml
collections:
  - name: git+https://github.com/Get-Sybers/BalrogsGate.git#/ansible_collections/get_sybers/
    type: git
    version: vX.Y.Z
```

`ansible-galaxy collection install --offline -r requirements.yml` installs them. From then on
the name is all that counts: a playbook imports `get_sybers.release.release_preflight`, and a
play takes a role by `get_sybers.release.<role>`.
