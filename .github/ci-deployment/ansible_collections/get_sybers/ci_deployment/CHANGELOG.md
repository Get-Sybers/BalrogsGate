# Changelog

## [Unreleased]

- Fail the plan on a tracked file that no rule places when the technology gate is narrowed to
  `change_plan_paths`, and name it. A changed file the gate was not told about no longer
  answers "not needed". `change_plan_not_needed` (`CI_PLAN_NOT_NEEDED`) names the files the
  gate does not depend on.
- Treat typos configuration (`_typos.toml`, `.typos.toml`, `typos.toml`) as documentation
  when planning the technology gate, and documentation tool configuration under `.github/`
  (`lychee.toml`, `.lycheeignore`, `.markdownlint-cli2.yaml`, typos) as at the root.

## [1.0.0]

- Add importable CI planning and staged release preflight for GitHub Actions.
