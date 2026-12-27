# Changelog

## [Unreleased]

- Add `get_sybers.ci_deployment.lint_repository` and its roles: `lint_find` finds the languages of a
  repository by their own files, `lint_unit` holds what the lint roles share, and `lint_common`, `lint_go`,
  `lint_ansible` and `lint_container` hold the checks. Each has a Molecule scenario that passes and one
  that has to fail. What a repository brings along runs as `balrogsgate-lint`, an account without
  rights that `lint_unit` makes.
- Add `get_sybers.ci_deployment.tool_pins` and the role of that name: hold the versions and
  checksums that a repository pins against the latest releases on GitHub and PyPI, fail when
  one is behind, and write them when `tool_pins_raise` is true.
- Write `untested` beside `run`: on a pull request, the changed files no CI job runs. They are the
  ones `change_plan_not_run` (`CI_PLAN_NOT_RUN`) names, each with its reason, and any changed
  workflow that does not start on a pull request.
- Fail the plan on a tracked file that no rule places when the technology gate is narrowed to
  `change_plan_paths`, and name it. A changed file the gate was not told about no longer
  answers "not needed". `change_plan_not_needed` (`CI_PLAN_NOT_NEEDED`) names the files the
  gate does not depend on.
- Add `get_sybers.ci_deployment.rules` and the `ruleset_check` role: fail when the default branch
  does not require `all_green` from GitHub Actions, or when a rule file under `.github/rulesets/`
  differs from the ruleset of its name on GitHub.
- Treat typos configuration (`_typos.toml`, `.typos.toml`, `typos.toml`) as documentation
  when planning the technology gate, and documentation tool configuration under `.github/`
  (`lychee.toml`, `.lycheeignore`, `.markdownlint-cli2.yaml`, typos) as at the root.

## [1.0.0]

- Add importable CI planning and staged release preflight for GitHub Actions.
