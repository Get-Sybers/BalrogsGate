# The stand-in collection

BalrogsGate's own CI runs `reusable-ansible.yml` on this collection with every
part of the gate switched on, so a change to the gate is run by the pull
request that makes it. The collection is as small as a caller can be and still
give every job something to do:

| Job of the gate | What it finds here |
| --- | --- |
| Lint, pins, changelog and build | the role, `scripts/check_pins.py`, `changelogs/`, and `ansible.posix` in `requirements.yml` |
| Sanity | `plugins/filter/greet.py` and its documentation |
| Unit | `tests/unit/` |
| Integration | `tests/integration/`, a play that uses the filter |
| Molecule | `extensions/molecule/`, whose two scenarios run the role on the runner itself |

The collection names `ansible.posix` in `galaxy.yml` and uses nothing of it: every
job has to get it from GitHub, because the gate keeps Ansible Galaxy out of reach.

`tox-ansible.ini` leaves one ansible-core and one Python, because the gate is
what is tested here and not the collection. Nothing uses it and nothing is
released from it.

The role `standin_greeting` writes the greeting of the filter `greet` to a file. One of its scenarios
passes, and in the other one the role has to refuse what it is given.
