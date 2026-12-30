#!/usr/bin/env bash
set -euo pipefail

# The first of four lines.
# The second of them.
# shellcheck disable=SC2034
# The third, because an instruction to a tool does not count.
# The fourth of them.
name=value

# Three lines are fine.
# This is the second.
# This is the third.
echo "one" # A comment behind code is no line of its own.
# ----------------------------------------------------------------
echo "two"
TODO_LIST=later
echo "$TODO_LIST" # FIXME: say what is left
