# The checks of this collection, as CI runs them. They need requirements.txt and test-requirements.txt.
.PHONY: conform upgrade lint pins changelog build sanity unit molecule

conform: lint pins changelog build sanity unit molecule

upgrade: ## raise every pin inside its bound, then judge the result
	python3 scripts/upgrade_pins.py
	$(MAKE) conform

lint: ## every hook of the repository, ansible-lint among them
	tox -e lint

pins:
	python3 scripts/check_pins.py --resolve-git

changelog:
	antsibull-changelog lint

build:
	ansible-galaxy collection build --force --output-path .tox/dist

sanity: ## ansible-test on the newest ansible-core of tox-ansible.ini
	tox --ansible --conf tox-ansible.ini -e sanity-py3.13-2.21

unit: ## where there are any; get_sybers.pre_commit tests the scripts that all four collections share
	test ! -d tests/unit || tox --ansible --conf tox-ansible.ini -e unit-py3.13-2.21

molecule: ## the scenarios, where there are any; they make the account that lints, with sudo
	test ! -d extensions/molecule || $(MAKE) -C ../../.. molecule
