# Changelog

## [Unreleased]

- The play `compare_rules` was `rules` in `get_sybers.ci_deployment`, which is gone. Its role `ruleset_check` is now `merge_rules`.
- Add `get_sybers.merge.compare_rules` and the `merge_rules` role: fail when the default branch
  does not require `all_green` from GitHub Actions, or when a rule file under `.github/rulesets/`
  differs from the ruleset of its name on GitHub.
- Add `get_sybers.merge.check_cases` and the `merge_cases` role: run every test case of a repository, and fail when one is
  not refused by the gate in its name, or for another reason than it gives.
- The roles follow the Ansible standards: tasks by stage, inputs that the inventory in `inventory/` supplies, and for each role a
  Molecule scenario that passes and one that has to fail.
