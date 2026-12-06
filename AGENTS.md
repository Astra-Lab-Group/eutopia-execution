# Working agreement

Read this before changing anything in this repository. It states what must stay true, not how
to do a task.

## What this repository is

The execution layer of Eutopia: six components between a tool asking for something and the
operating system doing it. The contracts are the deliverable until `PLAN` says otherwise; a
change that adds source before its contract is reviewed is rejected.

The design this implements is [Eutopia's architecture](https://github.com/Astra-Lab-Group/eutopia).
Where this repository and that document disagree about a boundary, the architecture wins and
the disagreement is a bug in this repository.

## Hard rules

1. **Isolation lives in the operating system.** No design, and no code, may put a security
   boundary behind an in-language predicate. A predicate is written by the process it
   constrains, edited by the same tool as everything else, and constrains call paths rather
   than capabilities.
2. **A failed confinement prevents the start.** "Could not confine" must never be reported as
   "ran anyway". This is the one place where the two must not collapse into one outcome.
3. **Every document is bilingual, with a pairing record.** `foo.md`, `foo.zh.md`,
   `foo.i18n.yaml`. After editing either side: `python3 scripts/verify-pairing.py --write`,
   then run the check and confirm it reports `OK`.
4. **A component is a Guix package.** This repository exports one package per component; a
   component is installed, versioned and replaced on its own.
5. **`master` receives nothing but merges.** Work happens on `feature/<topic>`, merges into
   `development`, and reaches `master` through a pull request. Unprotecting a branch to push
   to it is the bypass the protection exists to prevent.
6. **No private topology in committed content.** No internal hostnames, no fleet domains, no
   credential paths.

## Document rules

- Type first: reference states *what*, explanation states *why*, how-to states *steps*.
- Each document has a scope section stating what it fixes and at what granularity.
- Links, never copies. Two copies of one rule is a sync bug waiting.
- Mermaid for diagrams, never ASCII art. Tables beat diagrams when the content enumerable.

## Commits

- Signed (`commit.gpgsign` is set repository-locally; the identity is in `AGENTS.local.md`).
- One subject per commit. The message states what became true, not what was edited.
