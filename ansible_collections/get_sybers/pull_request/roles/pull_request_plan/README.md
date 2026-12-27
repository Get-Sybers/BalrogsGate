# pull_request_plan

Run against the verified `ci_candidate` inventory. Uses the merged PR diff or
pushed range; drift events and unavailable push comparisons run the gate.
Workflow definitions always trigger the gate. Without explicit patterns, the
gate takes every file that is neither documentation nor matched by
`pull_request_plan_not_needed`. With them, every tracked file has to be placed by
one of the two lists or be documentation: the plan fails on one that is not,
on every event, and names it. A changed file that is gone from the tree runs
the gate. On a pull request it also writes `untested`: the changed files no
CI job runs, which are the ones `pull_request_plan_not_run` names, each with the
reason, and any changed workflow that does not start on a pull request. Its
only persistent change is the dedicated GitHub output file, which is not
rewritten if its contents already match.
