---
id: "tpl-078"
title: "captain.sh register: the human chooses where the Captain's clone is"
status: completed
priority: medium
dependencies: ["tpl-069"]
touches:
  - "scripts/captain.sh"
  - "tests/captain.bats"
tags: ["template-maintenance", "host-modes", "approved"]
verify:
  - type: bash
    run: "bats tests/captain.bats"
completed_at: 2026-12-31
---

# The Place of the Captain's Clone

## Spec Reference

* `docs/specs/0004-host-assistant-modes.md` §4.2, §4.6, §5, decision M9
* `docs/adr/0015-host-assistant-modes.md` Decision 5

## Context & Scope

Until now `scripts/captain.sh` runs only in `~/.agenticwork/<owner>/<repo>/main`. That fixed path also keeps it from running in the shared checkout. From now on a note in the home folder does both.

In scope:
* **The state folder** is `~/.agenticwork/<owner>/<repo>/`, in lower case, with the owner and the name from the clone's origin. It holds `captain-run`, `captain-workspace` and the new `captain-clone`, whose only line is the full path of the clone. All three are written the same way: private, and replaced in one step. As today, no part of the folder's path below the home folder may be a link.
* **`register --workspace <path>`** notes the clone it is called from. It makes the checks of today's `require_clone` except the fixed path, and refuses while a run is active. It also keeps the workspace path, as `start` does, so that `exec` and `herdr` work before the first run. It names the place it replaces, if there is one, and deletes nothing.
* **Allowed places,** where links and different spellings of one folder must not get past the check:
  * Neither the clone nor the state folder is the project's folder (`--workspace`), or inside or around it.
  * Neither is a folder that a container mounts, or inside or around such a folder. All containers of this host count, not only dev containers, whatever their state. The source of a mount can have the forms that `find_checkout` knows. If Docker can't be asked, the place counts as not allowed.
  * The clone isn't the state folder or around it. A subfolder of it, like the suggested `main`, is fine.
* **Every other command** runs only from the noted clone. Without a usable note, or from another place, it refuses and says how to register.
* **No git in a place that isn't trusted yet:** in a checkout that the container can write to, even `git status` can start a program (ADR-0008). So the order is: `.git` is a real folder; read the origin from `.git/config` as a file, without looking for a repository and without includes; accept only today's spellings of `https://github.com/<owner>/<repo>` (no SSH, no login in the URL), with valid names; then compare with the note, or for `register` check the place. Only after that come `git status` and the rest.
* **`start`** checks the place again, with its own `--workspace`. After it has written the record, it also checks that the note still names this clone, because a `register` can run at the same moment. If it doesn't, it fails, and removes the record only if that still holds its own key.
* **`status`** shows the place of the clone.
* **Usage text:** how to create and register a clone, with `~/.agenticwork/<owner>/<repo>/main` as the suggestion.

A clone in the old fixed place has to be registered once, like any other. There is no other migration.

Out of scope:
* Creating, moving or deleting a clone: the assistant does that with `git`, as the skill says (`tpl-071`).
* The question to the human (`tpl-071`) and the docs (`tpl-072`).

## Acceptance Criteria

* [ ] A clone in any allowed folder works after `register`, also with spaces and umlauts in its path; before that, every command except the help and `register` refuses and names `register`.
* [ ] `register` refuses, with the reason and without changing the note: in the container, during an active run, for a dirty clone, one with commits that GitHub doesn't have, a linked worktree, another branch, an origin that isn't on GitHub, an SSH origin, and one with a login in it, which it doesn't print.
* [ ] It refuses the project's folder, and a folder inside and around it, for each path spelling that `exec` accepts and through a link. The same for a mount of any container, running or stopped, with or without the Dev Containers label and in each form of its source, and for a Docker that doesn't answer.
* [ ] In a place that isn't allowed or noted, neither `register` nor another command starts a program that the checkout's Git configuration names.
* [ ] It refuses the state folder itself and a folder around it as the clone's place, and accepts the suggested one. It refuses a state folder that is a link, is inside the project or is mounted by a container.
* [ ] `start` refuses if a container that mounts the clone was created after `register`.
* [ ] After `register` from a second clone, the first one refuses to run, and `status` shows the new place. `exec` works after `register` without `--workspace` and without a run.
* [ ] A `register` from another clone while `start` is waiting for GitHub leaves no active run behind.
* [ ] Two clones whose origins differ only in upper and lower case share one state folder.
* [ ] A missing, empty, damaged or linked `captain-clone`, and one that names a folder that is gone, never let a command run.
* [ ] `just check-template` passes.

## Verification

* `bats tests/captain.bats`, with `gh` and `docker` stubbed and a local repository as GitHub
* `just check-template`
