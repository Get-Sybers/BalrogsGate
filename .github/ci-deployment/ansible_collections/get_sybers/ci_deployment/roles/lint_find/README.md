# lint_find

Run on localhost. Reads the tracked files of the checkout and finds each language
by the files it is managed with, as the table in `vars/main.yml` says. It adds
every language to the inventory group `lint_languages`, where its tools are
installed once, and every folder of it to `lint_units`, where it is linted.

A new language is a role named `lint_<language>` and a row in that table. The role
has `tasks/install.yml` for what all its folders share and `tasks/main.yml` for the
checks of one folder. Nothing else changes.

What lies below `testdata/`, `vendor/`, `third_party/` or `node_modules/` is not
the repository's own and is not looked at.
