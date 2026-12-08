# eutopia-execution

English | [中文](README.zh.md)

Starting a program, confining it, deciding whether it may run at all, asking a human when
the consequence warrants it, and owning the lifetime of work that outlives one call.

## What this repository is

Six components that sit between a tool asking for something and the operating system
doing it:

| Component | Responsibility |
|:--|:--|
| `eutopia-subprocess` | Starts a program with its arguments, and owns its lifetime |
| `eutopia-sandbox` | Establishes the constraints a process runs under |
| `eutopia-sandbox-policy` | Resolves what this session, in this workspace, may reach |
| `eutopia-permission` | Decides whether one operation is permitted, before it starts |
| `eutopia-approval` | Asks a human before an operation with consequences |
| `eutopia-jobs` | Background work: submit, query, cancel, collect |

**A component is a Guix package; a repository is where the source lives.** This repository
exports six packages that are installed, versioned and replaced independently.

## Read in this order

| Document | States |
|:--|:--|
| [Process](docs/process.md) | What starting a program means, and what the component refuses to interpret |
| [Confinement](docs/confinement.md) | The four classes of constraint, and why one answer serves several enforcers |
| [Permission](docs/permission.md) | The decision that precedes the start |
| [Approval](docs/approval.md) | Asking a human, and failing closed |

## Ground

The design this repository implements is in
[Eutopia's architecture](https://github.com/Astra-Lab-Group/eutopia), at the layer and
boundary level. This repository states the components' contracts; where the two disagree,
the architecture is what the components are written against.

**Isolation lives in the operating system.** A Scheme predicate that denies `system` is
written by the process it constrains, edited by the same tool as everything else, and
constrains call paths rather than capabilities. Nothing here takes a security boundary into
the language.

## Build and check

```
guix shell -D -f guix.scm -- make check
```

## Licence

AGPL-3.0-or-later. See [LICENSE](LICENSE).
