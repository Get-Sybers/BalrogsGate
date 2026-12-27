# release_preflight

Run against the verified `ci_candidate` inventory on an unprivileged runner.
Requires a protected tag push on `main` and the four local staged release
adapters. It does not configure GitHub environments, request OIDC credentials,
run adapters, or deploy.
