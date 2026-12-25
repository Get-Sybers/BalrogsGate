# BalrogsGate's own checks, as its CI runs them. `make conform` runs both.
# lint needs Go and shellcheck; test needs Ruby, Go, Git, Bash, jq, yq, the
# pinned Ansible of the collection's requirements.txt, and Docker for one test.
.PHONY: conform lint test

conform: lint test

lint: ## actionlint over every workflow and template, shellcheck over the scripts
	bash .github/scripts/lint.sh

test: ## the planner, layout, workflow and controller tests
	bash .github/scripts/test.sh
