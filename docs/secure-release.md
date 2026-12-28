# Shared secure release pipeline

Public `Get-Sybers/BalrogsGate` is the canonical source for validation and release
workflows ([catalogue](ci-workflow-standard.md#catalogue)). Project repositories
keep thin callers, their mandatory configuration files, and the release
adapters `lint.sh`, `test.sh`, `build.sh` and `deploy.sh`. Use the same `staging` and
`production` environment names and promotion contract for both visibilities.

## How callers consume CI

| Caller | Distribution | Trust boundary |
| --- | --- | --- |
| Private and public | Thin caller uses `Get-Sybers/BalrogsGate/.github/workflows/<file>@vX.Y.Z`. No access setting or token is needed because BalrogsGate is public. | Pin an exact, immutable release and review version bumps. No caller is given a secret of BalrogsGate; its workflow definitions and logs are public. |

Copy the matching `templates/ci-*.yml` and, where needed, `release.yml`,
`links.yml`, `update.yml` and `scorecard.yml`, replacing
`REPLACE_WITH_BALROGSGATE_VERSION` with a published BalrogsGate release tag,
for example `v1.0.0`. Do not pin `main` or use rolling tags such as `v1`.
The Ansible CI and staged release templates also need
`templates/ci-deployment/requirements.{yml,txt}` in
`.github/ci-deployment/`, pinned to the same release tag. Promote pin bumps through
reviewed PRs; review all transitive actions and dependencies for public
availability.

### How BalrogsGate is released

By its changelog, [as every repository can be](caller-implementation.md#releasing-the-version-the-changelog-names):

1. Run [every test case in BalrogsFurnace](testing.md#running-the-cases). They call the `main` that is released.
2. In a pull request, rename `## [Unreleased]` in `CHANGELOG.md` to `## [X.Y.Z] - YYYY-MM-DD` and put an empty one above it.
3. Merge it.
4. Start the action **Release** with `publish` ticked. It shows the version and its notes, calls every stage of `ci.yml`, and
   then what only a release needs. Once all of it has passed, it makes the tag and the release, with that section as the notes.
   Without the tick it does the same and publishes nothing.

**Release immutability** is on, and a ruleset lets nobody move or delete a tag `v*`. So a published version stays as it is:
release a new patch version for a fix.

[GitHub reusable workflow access rules](https://docs.github.com/en/actions/reference/workflows-and-actions/reusing-workflow-configurations#access-to-reusable-workflows)

## Release contract

1. **Validate.** Use the [lint-first CI](ci-workflow-standard.md): lint,
   then the technology gate, on ephemeral GitHub-hosted runners without
   secrets or OIDC. Do not execute public fork code under
   `pull_request_target`. Require the `all_green` check on `main`; protect
   workflow files, project adapters, and `CODEOWNERS`.
2. **Build once.** Limit creation, modification, and deletion of `v*` tags with
   an active tag ruleset and tightly scoped release identities. The workflow
   also requires the tagged commit to be an ancestor of caller `main` before
   running repository code. Lint, test and build run as ordered jobs without
   deployment credentials, and the build uploads one artifact with a SHA-256
   manifest that each deployment job verifies after extracting the mode-preserving
   archive. Payloads must be nonempty and cannot contain symlinks. Pending
   release runs are queued (up to GitHub's queue limit). Retain the artifact for the
   approval window. Where supported, add attestations and verify the digest
   before promotion; the starter does not configure attestations.
   The GoReleaser release workflow applies the same ancestry check before
   building, requires an enabled, unsplit SHA-256 `checksums.txt` configuration,
   verifies that manifest, attests its subjects and only then uploads them.
3. **Stage.** Download that run's artifact and deploy it using the `staging`
   identity. Make smoke tests part of `deploy.sh` and fail the job if they
   fail. Do not rebuild on the deployment runner.
4. **Promote.** After staging succeeds and an independent reviewer approves,
   deploy the same run artifact to `production` with a separate identity.
   Record the tag, source SHA, run, artifact digest and approver in release
   evidence. Roll back by redeploying a previously approved artifact, not by
   moving a release tag.

## Configure before enabling release

| Control | `staging` | `production` |
| --- | --- | --- |
| Allowed deployment refs | Explicit selected **tag** policy `v*` | Same selected tag policy |
| Approval | Automated smoke tests | Independent approval; prevent self-review and administrator bypass where supported |
| Deployment identity | Staging-only, short-lived OIDC role | Separate production role; bind to the expected repository ID, environment, release refs and workflow identity where the provider supports those claims |

Pre-create both environments in **every releasing caller**. BalrogsGate's own
environments and protection rules do not propagate. An environment named by
a workflow can be created without protection rules; its existence alone does
not prove that it is gated. Don't use `Protected branches only` as a
substitute for a selected tag policy. GitHub's built-in required reviewers
are public-only on Free, Pro and Team. Where unavailable, require a separate
deployment-side approval that binds the artifact and controls production
authorization; leave the production role unconfigured until that gate has
been verified. A manual workflow dispatch is not equivalent to independent
approval. If there is no independent approver, keep production disabled
until one is available.

Configure `.github/scripts/lint.sh`, `.github/scripts/test.sh`, `.github/scripts/build.sh` and
`.github/scripts/deploy.sh`. `deploy.sh` receives `DEPLOY_ENV` and
`RELEASE_ARTIFACT_PATH` (the checksum-verified directory holding the built
file, or the built directory's contents); it must fail non-zero on any deploy
or smoke-test failure. Use environment variables for non-secret project/provider IDs. Avoid
`secrets: inherit` and long-lived keys. The release caller must allow
`id-token: write` for OIDC; the reusable workflow grants it only to deployment
jobs. Before migrating, pilot one private and one public repository. Verify
that fork CI has no write token, a tag off `main` is rejected, staging failure
blocks production, and no production identity can be used without approval.

For LXC, keep its existing container deployment adapter and use the same
stages. Federate GitHub OIDC into Google Cloud with separate staging and
production service identities, and promote the already-built image by digest.

[GitHub deployment protection and plan limits](https://docs.github.com/en/actions/reference/workflows-and-actions/deployments-and-environments#deployment-protection-rules)

### Ansible preflight

The staged release template enables `ansible-preflight`. Land the
[controller manifest](caller-implementation.md#ansible-deployment-controller)
on `main` before tagging. Before any project script runs or deployment job
becomes eligible, read-only preflight checks for a protected `v` tag push,
ancestry on `main`, a relative artifact path, and readable release adapters.
A run that is started for anything but a `v` tag, or for a tag that was not
pushed while the preflight is on, fails at its first step and checks out
nothing: it is never skipped, because a skipped release ends without a failure.
Only after ancestry is checked does the job read the tagged checkout's
manifest and install the controller from GitHub. It does not configure or audit GitHub environments, reviewers
or cloud trust; these protections must still be verified separately as above.
