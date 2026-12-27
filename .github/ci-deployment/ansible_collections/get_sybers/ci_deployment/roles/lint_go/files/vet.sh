# shellcheck shell=bash
# Written by .github/scripts/gates.rb from reusable-go.yml; do not edit.
read -r -a flags <<< "$VET_FLAGS"
go vet "${flags[@]}" ./...
