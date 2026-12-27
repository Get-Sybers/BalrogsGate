# lint_ansible

Lints one collection with its own toolchain, in a home of its own: ansible-lint over
the repository, the build of the collection, and where their files are there the pins
(`scripts/check_pins.py`), the changelog (`changelogs/config.yaml`) and the sanity
tests (`tox-ansible.ini`).

The collection needs an `ansible.cfg`, beside it or at the root, a `requirements.yml`,
and a `test-requirements.txt` or `requirements.txt`, beside it or at the root. Where
that file pins ansible-core, its version is the one that counts.
