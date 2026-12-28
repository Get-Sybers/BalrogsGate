# BalrogsGate's own tests, by the stage of its CI that runs them. The hooks are run by prek.
# lint needs Ruby and Git; unit also needs Go, Bash and the pinned Ansible of the collection's
# requirements.txt, which gets the jq and the yq of GitHub's runner; integration also needs Docker for one test; molecule needs
# the requirements.txt and test-requirements.txt of get_sybers.pre_commit, Go, gh,
# CI_GITHUB_TOKEN, and sudo to make the account that lints; shell needs shellcheck and shfmt.
.PHONY: conform lint unit integration molecule shell

conform: lint unit integration molecule

lint: ## is it written correctly: the rules that every workflow, template and role is held to
	bash .github/scripts/tests.sh lint

unit: ## does each part work alone: every step of the workflows
	bash .github/scripts/tests.sh unit

integration: ## do the parts work together: whole runs, with the real Ansible and a real registry
	bash .github/scripts/tests.sh integration

molecule: ## every scenario of every role, side by side
	bash .github/scripts/molecule.sh

shell: ## the scripts, with the tools that reusable-shell.yml installs
	shellcheck .github/scripts/*.sh
	shfmt -d .github/scripts
