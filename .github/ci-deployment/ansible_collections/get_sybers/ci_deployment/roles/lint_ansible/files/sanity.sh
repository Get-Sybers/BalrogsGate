# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-ansible.yml; do not edit.
tox --ansible -e "$TOX_ENV" --conf tox-ansible.ini --notest
for site in ".tox/$TOX_ENV"/lib/python3*/site-packages; do
  rm -rf "$site/ansible_collections"
  cp -R "$RUNNER_TEMP/collections/ansible_collections" "$site/"
done
tox --ansible -e "$TOX_ENV" --conf tox-ansible.ini
