# Replica checks in many worktrees, M5 Max

The two replica checks of `gmake test-host` take 1,995 s of CPU. A worktree with the
same explorer as one that passed takes 0.2 s. 11 of 18 worktrees had the same one.

- [Jan 1, replica checks shared between worktrees](../many-worktrees.md)
