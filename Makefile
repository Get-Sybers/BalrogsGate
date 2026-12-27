# BalrogsGate's own checks, as its CI runs them. `make conform` runs both.
# lint needs Go and shellcheck; test needs Ruby, Go, Git, Bash, jq, yq, the
# pinned Ansible of the collection's requirements.txt, and Docker for one test;
# molecule needs its molecule-requirements.txt too, Go, gh and CI_GITHUB_TOKEN.
.PHONY: conform lint test molecule

conform: lint test molecule

lint: ## actionlint over every workflow and template, shellcheck over the scripts
	bash .github/scripts/lint.sh

test: ## the planner, layout, workflow and controller tests
	bash .github/scripts/test.sh

molecule: ## every scenario of every lint role: converge, a second run that changes nothing, verify
	bash .github/scripts/molecule.sh
