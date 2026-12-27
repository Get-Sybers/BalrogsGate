# Get-Sybers CI deployment collection

`get_sybers.ci_deployment.plan` selects a technology gate and writes only the
boolean `run` to a step-owned GitHub output file.
`get_sybers.ci_deployment.release_preflight` checks the release event, tag,
ancestry and staged release adapter files without deploying anything.
`get_sybers.ci_deployment.rules` reads the rules GitHub enforces and fails when
the default branch does not require `all_green`, or when a file under
`.github/rulesets/` is not the ruleset of its name on GitHub. It changes nothing.
`get_sybers.ci_deployment.tool_pins` holds the tools a repository pins against
their latest releases, and raises them when it is told to.
`get_sybers.ci_deployment.lint` finds the languages of a repository by the files they
are managed with and lints each with the role of its name, `lint_<language>`, side by
side. `reusable-gate-lint.yml` runs it, from its own commit and without a manifest.

Install from GitHub through a manifest pinned to an immutable BalrogsGate `vX.Y.Z` release tag
(see `templates/ci-deployment/requirements.yml`):
`ansible-galaxy collection install --offline -r requirements.yml -p <path>`.
Every entry point can be statically imported with `ansible.builtin.import_playbook`
or run by FQCN. Put `<path>` on `ANSIBLE_COLLECTIONS_PATH`.
Use an explicit localhost inventory (`-i localhost,`).

The GitHub workflow supplies its candidate checkout in `CI_SOURCE`, plus
GitHub-generated event/ref/SHA and PR parent metadata. The `ci_context` role
checks the metadata against Git and creates an in-memory local inventory. The
other roles use that inventory, not any inventory supplied by a PR.
See the BalrogsGate caller implementation guide for adoption and trust requirements.
