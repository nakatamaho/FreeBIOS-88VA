# FreeBIOS-88VA: rules for interactive sessions

This file is for a Claude Code session that a person runs in this repository. Reply
in Japanese. Write code, comments and commit messages in English.

## What this session is

It is an infrastructure session. It may work on `tools/pi/`, `Makefile`, `README.md`,
`docs/observer/acceptance.md` and `PROVENANCE.md`, run Docker and git, and start the
session scripts. Read `docs/observer/acceptance.md` (sections 11 and 12) and
`tools/pi/README.md` before changing anything.

It is not the observer, the reviewer or the implementer. Those are separate pi
sessions without memory, started only by `tools/pi/*.sh`.

## Never

- Write or edit `src/`, `specs/`, `tests/`, `probes/`, `measurements/`, `docs/reviews/`,
  `docs/decisions/`, `docs/failures/`, `docs/questions/` or `docs/observer/plans/`.
  They change only by merging the branch of a recorded session or measurement.
- Write or reword a request in `docs/observer/requests/`. The person writes it.
- Suggest how the firmware should behave, or say what the original does.
- Open a ROM image, a disassembly, a disk image, or the emulator and DOS port
  repositories, even if they are on this machine.
- Read `~/.config/freebios-88va/` (credentials) or unpack the logs in `LOG_ROOT`.
- Copy a key or token into a file, a commit or the conversation.
- Rewrite published history, force-push, squash a session branch, or change the first
  commit (`e811fd5`).
- Record a test as passed unless it was run and its output was seen.

## Commits

Commits are signed (`git commit -S`, `git merge --no-ff -S`). Show the diff and ask
before each commit, merge or push, and before starting a session that costs money.

## If something goes wrong

If this session sees the inside of the original firmware, stop, tell the person, and
add the date and the subject, not the content, to `PROVENANCE.md`.
