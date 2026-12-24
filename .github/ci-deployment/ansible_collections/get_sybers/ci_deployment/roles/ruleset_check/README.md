# ruleset_check

Run against the verified `ci_candidate` inventory. Reads the rules GitHub
enforces and fails when the default branch does not require `all_green` from
GitHub Actions, or when a file under `.github/rulesets/` differs from the
ruleset of its name on GitHub or names one that does not exist. A parameter
GitHub adds on its own and the file does not mention is not a difference. It
reports every difference in one failure and changes nothing: applying a
ruleset stays with the repository's owner. See `meta/argument_specs.yml` for
inputs.
