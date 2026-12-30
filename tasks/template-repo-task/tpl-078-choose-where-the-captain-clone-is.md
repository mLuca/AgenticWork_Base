---
id: "tpl-078"
title: "captain.sh register: the human chooses where the Captain's clone is"
status: pending
priority: medium
dependencies: ["tpl-069"]
touches:
  - "scripts/captain.sh"
  - "tests/captain.bats"
tags: ["template-maintenance", "host-modes"]
verify:
  - type: bash
    run: "bats tests/captain.bats"
---

# The Place of the Captain's Clone

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.2, §4.6, §5, decision M9
* `docs/adr/0015-host-assistant-modes.md` Decision 5

## Context & Scope

Until now `scripts/captain.sh` runs only in `~/.agenticwork/<owner>/<repo>/main`. That fixed path also keeps it from running in the shared checkout. From now on a note in the home folder does both.

In scope:
* **The state folder** is `~/.agenticwork/<owner>/<repo>/`, in lower case, with the owner and the name from the clone's origin. It holds `captain-run`, `captain-workspace` and the new `captain-clone`, whose only line is the full path of the clone. All three are written the same way: private, and replaced in one step.
* **`register --workspace <path>`** notes the clone it is called from. It makes the checks of today's `require_clone` except the fixed path, and refuses while a run is active. It names the place it replaces, if there is one, and deletes nothing.
* **Allowed places:** not the project's folder (`--workspace`), a folder inside it or a folder around it. Not a folder that a dev container of this host mounts, whatever its state, nor one inside or around such a mount. The same holds for the state folder. If Docker can't be asked, the place counts as not allowed. Links and different spellings of one folder must not get past this.
* **Every other command** runs only from the noted clone. Without a usable note, or from another place, it refuses and says how to register. Finding that out must not run anything from a checkout that the container can write to: read the origin, but call no `git status` there.
* **`start`** checks the place again, with its own `--workspace`.
* **`status`** shows the place of the clone.
* **Usage text:** how to create and register a clone, with `~/.agenticwork/<owner>/<repo>/main` as the suggestion.

A clone in the old fixed place has to be registered once, like any other. There is no other migration.

Out of scope:
* Creating, moving or deleting a clone: the assistant does that with `git`, as the skill says (`tpl-071`).
* The question to the human (`tpl-071`) and the docs (`tpl-072`).

## Acceptance Criteria

* [ ] A clone in any allowed folder works after `register`, also with spaces and umlauts in its path; before that, every command except the help and `register` refuses and names `register`.
* [ ] `register` refuses, with the reason and without changing the note: in the container, during an active run, for a dirty clone, one with commits that GitHub doesn't have, a linked worktree, another branch, and an origin that isn't on GitHub.
* [ ] It refuses the project's folder, and a folder inside and around it, for each path spelling that `exec` accepts and through a link. The same for a mount of a dev container, running or stopped, and for a Docker that doesn't answer.
* [ ] `start` refuses if a container that mounts the clone was created after `register`.
* [ ] After `register` from a second clone, the first one refuses to run, and the workspace path is still known.
* [ ] Two clones whose origins differ only in upper and lower case share one state folder.
* [ ] A missing, empty, damaged or linked `captain-clone`, and one that names a folder that is gone, never let a command run.
* [ ] `just check-template` passes.

## Verification

* `bats tests/captain.bats`, with `gh` and `docker` stubbed and a local repository as GitHub
* `just check-template`
