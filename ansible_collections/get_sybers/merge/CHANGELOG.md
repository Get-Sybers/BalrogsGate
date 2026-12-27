# Changelog

## [Unreleased]

- The play `rules` comes from `get_sybers.ci_deployment`, which is gone. Its role `ruleset_check` is now `merge_rules`.
- Add `get_sybers.merge.rules` and the `merge_rules` role: fail when the default branch
  does not require `all_green` from GitHub Actions, or when a rule file under `.github/rulesets/`
  differs from the ruleset of its name on GitHub.
