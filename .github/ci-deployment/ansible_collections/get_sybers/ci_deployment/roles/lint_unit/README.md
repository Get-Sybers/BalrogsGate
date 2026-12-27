# lint_unit

What the lint roles of all languages share. Its `main` gives one host of the group
`lint_units` a copy of the checkout, runs the role of its language there, and fails
when a check of it has failed. A language's role uses the other task files:

| File | Does |
| --- | --- |
| `needs.yml` | Holds the language to the files it is managed with and names each that is missing |
| `check.yml` | Runs one script of the role's `files/`, keeps what it says among the reports, and goes on after a failure unless the check is `needed` |

The scripts are copies of steps in BalrogsGate's reusable workflows, written by
`.github/scripts/gates.rb`, and so are the pins in `vars/main.yml`. They run without
the controller's settings and without its token.
