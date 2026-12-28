# Changelog

## [Unreleased]

- `pre_commit_common` holds the changelog to the form that a release reads.
- Add `get_sybers.pre_commit.lint_repository` and its roles: `pre_commit_find` finds the languages of a repository by
  their own files, `pre_commit_unit` holds what the lint roles share, and `pre_commit_common`, `pre_commit_go`, `pre_commit_ansible`
  and `pre_commit_container` hold the checks. What a repository brings along runs as `balrogsgate-lint`, an account
  without rights that `pre_commit_unit` makes.
- `pre_commit_common` checks that the documents keep up with the files.
- `pre_commit_ansible` installs `cryptography` below 51, where the collection does not pin it, because `ansible-core`
  imports the DSA keys that 51 deprecates.
- No role starts a shell: the comment budget, the documents, the version of an image and the structure of a Go module are worked
  out with tasks and templates.
