---
id: "tpl-080"
title: "captain.sh: refuse a clone with borrowed or hard-linked objects, and limit the time of the container lookup"
status: completed
priority: medium
dependencies: ["tpl-078"]
touches:
  - "scripts/captain.sh"
  - "tests/captain.bats"
tags: ["template-maintenance", "host-modes", "approved"]
verify:
  - type: bash
    run: "bats tests/captain.bats"
completed_at: 2027-01-01
---

# The Clone's Own Objects, and a Docker That Doesn't Answer

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.6, §5
* `docs/adr/0015-host-assistant-modes.md` Decision 5
* Two follow-ups of `tpl-078`

## Context & Scope

**Objects.** The Captain's clone must not depend on files that a container can write. `register` checks where the clone is, but not where its Git objects are. `git clone --shared` or `--reference` leaves them in the other repository (`.git/objects/info/alternates`), and `git clone <local folder>` makes hard links, which are the same files under a second name. If the other repository is the shared checkout, an agent can change what the Captain's `git` reads, `scripts/captain.sh` included. The origin URL doesn't show it, because it can be corrected afterwards.

**Docker.** `exec` and `herdr` look up the container with `docker_cli`, which has no time limit. If Docker hangs, so does the Captain. `ask_docker` has had a limit since `tpl-078`.

In scope:
* **`register` and `start` refuse** a clone if one of these is true:
  * `.git/objects/info/alternates` exists, whatever it contains and wherever it leads;
  * `.git/objects` is not a real folder, or anything in it is a symbolic link;
  * `.git/commondir` exists, also as a dangling link: Git then reads objects and configuration from another folder;
  * a file in `.git/objects` has more than one hard link.
* **No exception** (decided by the human on 2027-01-01) for a second repository that no container can reach: the script can't tell, and a fresh clone from GitHub solves it.
* **Before any `git`:** the check only reads the file system, and runs after the check of the place and before `enter_clone`. If it can't be done completely, for example because `find` fails, the clone counts as not allowed.
* **The message** names the reason and says to clone again from `https://github.com`, without `--shared` and `--reference`. Nothing is repaired or deleted.
* **The container lookup** of `exec` and `herdr` (`find_container`, `find_checkout`) asks Docker through `ask_docker`, so each question has the limit `DOCKER_SECONDS`. After the first one without an answer, the command stops with exit code 1, and nothing runs in the container.

Checked on 2027-01-01 with Git Bash on Windows (NTFS): `find <clone>/.git/objects \( -type l -o -type f -links +1 \) -print` lists the pack files of a clone from a local folder, and nothing for a clone made with `--no-hardlinks` or for one from GitHub.

Out of scope:
* A time limit for the `docker exec` that runs the recipe or `herdr`: both may rightly take long.
* The same check in the other commands. They run only from the registered place, as with the check of the mounts.
* A second Docker on the host: a documented limit (`tpl-082`).
* `.agents/skills/captain/SKILL.md`: it already forbids `--shared`, `--reference` and a clone from a local folder.

Notes from the plan review:
* `tests/captain.bats` clones from a local folder in three places, which makes hard links: in `setup`, in `clone_at`, and in one test before it (`git clone` with `insteadOf`). Each needs `--no-hardlinks`, unless the test is about hard links.
* `ask_docker` keeps the line break at the end of `ANSWER`, which `$(...)` removes. `find_container` relies on that when it strips the final dot.

`scripts/captain.sh` is a protected file, so the human merges this PR.

## Acceptance Criteria

* [x] `register` refuses a clone made with `--shared`, with `--reference`, and from a local folder with hard links, each with its origin set to GitHub's URL afterwards. The note and the kept workspace path stay as they were.
* [x] It refuses an `alternates` file that is empty or a dangling link, a `.git/objects` that is a link, a file or contains a link, and a `.git/commondir` that is a file or a dangling link.
* [x] `start` refuses a registered clone that got any of these since, and starts no run.
* [x] In all these cases no `git` command has run in the clone.
* [x] An ordinary clone is accepted, also with spaces and umlauts in its path, with packed and loose objects, and with a linked worktree next to it.
* [x] A failing `find` leads to a refusal.
* [x] With a `docker` that hangs at the list, at the facts about a container or at its mounts, `exec` and `herdr` exit 1 within the limit, name Docker as the reason, and never call `docker exec`.
* [x] A recipe that takes longer than `DOCKER_SECONDS` isn't interrupted, and its output and exit code are still passed on.
* [x] The container is found as before: labels with line breaks, empty labels, several containers, and all path spellings that the existing tests cover.
* [x] Only bash 3.2 and POSIX options of `find` are used.

## Verification

* `bats tests/captain.bats`, with `docker` and `gh` stubbed, and real `git clone` calls for the three kinds of clone
