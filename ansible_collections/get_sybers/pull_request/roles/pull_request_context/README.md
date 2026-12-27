# pull_request_context

Run on localhost. Validates the event, requires the candidate checkout to match
its expected commit, and creates the `ci_candidate` in-memory inventory group.
For pull requests it verifies both parents of GitHub's proposed merge commit,
and names the local target `pr-<number>`; no PR data can select a remote host.
Sensitive inputs are never passed through the environment or command line. Put
them in an ansible-vault encrypted file (`CI_VAULT_FILE`), unlocked with
`--vault-password-file`. They are loaded with `no_log` into the single host
variable `pull_request_secrets`, so they cannot override validated inputs.
See `meta/argument_specs.yml` for inputs.
