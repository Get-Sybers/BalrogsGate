#!/usr/bin/env bash
# What the collections of BalrogsGate have in common is written in get_sybers.pre_commit and copied from there to the
# others. Run this after a change to one of these files; tests/collections.rb holds them to each other.
set -euo pipefail

common=(
  .ansible-lint LICENSE Makefile meta/runtime.yml requirements.txt scripts/check_pins.py scripts/upgrade_pins.py
  test-requirements.txt tests/unit/test_pins.py tox-ansible.ini tox.ini
)
cd ansible_collections/get_sybers
for collection in pull_request merge release; do
  for file in "${common[@]}"; do
    mkdir -p "$collection/$(dirname "$file")"
    cp "pre_commit/$file" "$collection/$file"
  done
done
# The scenarios of the three that work on a candidate prepare it in the same way.
for collection in merge release; do
  mkdir -p "$collection/extensions/molecule/shared/tasks"
  cp pull_request/extensions/molecule/shared/{prepare,cleanup}.yml "$collection/extensions/molecule/shared/"
  cp pull_request/extensions/molecule/shared/tasks/commit.yml "$collection/extensions/molecule/shared/tasks/"
done
cp pull_request/extensions/molecule/shared/api.py merge/extensions/molecule/shared/
