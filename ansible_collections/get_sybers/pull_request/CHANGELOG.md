# Changelog

## [Unreleased]

- The plays `plan_gate` and `compare_pins` were `plan` and `tool_pins` in `get_sybers.ci_deployment`, which is gone. `ci_context`
  is now `pull_request_context`, `change_plan` is `pull_request_plan` and `tool_pins` is `pull_request_pins`, and
  their variables have these names in front.
- Add `get_sybers.pull_request.compare_pins` and the role `pull_request_pins`: hold the versions and
  checksums that a repository pins against the latest releases on GitHub and PyPI, fail when
  one is behind, and write them when `pull_request_pins_raise` is true.
- Write `untested` beside `run`: on a pull request, the changed files no CI job runs. They are the
  ones `pull_request_plan_not_run` (`CI_PLAN_NOT_RUN`) names, each with its reason, and any changed
  workflow that does not start on a pull request.
- Fail the plan on a tracked file that no rule places when the technology gate is narrowed to
  `pull_request_plan_paths`, and name it. A changed file the gate was not told about no longer
  answers "not needed". `pull_request_plan_not_needed` (`CI_PLAN_NOT_NEEDED`) names the files the
  gate does not depend on.
- Treat typos configuration (`_typos.toml`, `.typos.toml`, `typos.toml`) as documentation
  when planning the technology gate, and documentation tool configuration under `.github/`
  (`lychee.toml`, `.lycheeignore`, `.markdownlint-cli2.yaml`, typos) as at the root.
- The roles follow the Ansible standards: tasks by stage, inputs that the inventory in `inventory/` supplies, and for each role a
  Molecule scenario that passes and one that has to fail.
