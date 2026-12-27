# lint_common

Lints what every repository has, whatever its languages: the hooks of
`.pre-commit-config.yaml`, links and anchors inside the repository, the spelling of
the documentation and the share of comments. It leaves out the hooks that the gate
before this one has run, and the linter of a language that has a role of its own here.
