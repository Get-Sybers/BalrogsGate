# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-ansible.yml; do not edit.
tox --ansible --conf tox-ansible.ini --gh-matrix --matrix-scope sanity
