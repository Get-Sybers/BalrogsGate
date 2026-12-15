# change_plan

Run against the verified `ci_candidate` inventory. Uses the merged PR diff or
pushed range; drift events and unavailable push comparisons run the gate.
Workflow definitions always trigger the gate. Without explicit patterns, it
skips documentation-only changes. Its only persistent change is the dedicated
GitHub output file, which is not rewritten if its contents already match.
