## What changes

<!-- What this does and why. Name the issue it belongs to. -->

## What callers notice

<!-- What a repository that calls BalrogsGate has to do or will see, or "nothing". -->

## Checklist

- [ ] The title is `type(scope): summary`, as it becomes the commit on `main`.
- [ ] `make conform` passes, or CI has run what cannot run here.
- [ ] `CHANGELOG.md` says what callers notice.
- [ ] What a gate refuses anew, or no longer, has its [case in BalrogsFurnace](https://github.com/Get-Sybers/BalrogsGate/blob/main/docs/testing.md#adding-a-case).
- [ ] A changed step of a tier was carried over with `.github/scripts/one-job.rb` and `gates.rb`.
