# Changelog

## [Unreleased]

- Add `get_sybers.lint.lint_repository` and its roles: `lint_find` finds the languages of a repository by
  their own files, `lint_unit` holds what the lint roles share, and `lint_common`, `lint_go`, `lint_ansible`
  and `lint_container` hold the checks. What a repository brings along runs as `balrogsgate-lint`, an account
  without rights that `lint_unit` makes.
