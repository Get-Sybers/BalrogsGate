# Changelog

## [Unreleased]

- The play `check_release` was `release_preflight` in `get_sybers.ci_deployment`, which is gone. Its role kept that name.
- The roles follow the Ansible standards: tasks by stage, inputs that the inventory in `inventory/` supplies, and for each role a
  Molecule scenario that passes and one that has to fail.
