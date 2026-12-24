# Changelog

## [Unreleased]

- Add `get_sybers.ci_deployment.rules` and the `ruleset_check` role: fail when the default branch
  does not require `all_green` from GitHub Actions, or when a rule file under `.github/rulesets/`
  differs from the ruleset of its name on GitHub.
- Treat typos configuration (`_typos.toml`, `.typos.toml`, `typos.toml`) as documentation
  when planning the technology gate, and documentation tool configuration under `.github/`
  (`lychee.toml`, `.lycheeignore`, `.markdownlint-cli2.yaml`, typos) as at the root.

## [1.0.0]

- Add importable CI planning and staged release preflight for GitHub Actions.
