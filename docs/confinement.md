# Confinement

English | [中文](confinement.zh.md)

The constraints a process runs under, and the one place their combination is resolved.

`eutopia-sandbox` is one component. Its shape — the four exports, the service read by key,
state owned by the instance — is the component contract in the core repository, under
Assembly, §What a component is.

## The service

**The component publishes the key `eutopia-sandbox`.** One key holds both halves: what a
session in a workspace may reach, and what a process runs under.

| Operation | Answers |
|:--|:--|
| `resolve` | What a session, in a workspace, may reach, under the mode the session carries |
| `mode-of` | The mode a session's record carries, or the deployment default |
| `set-mode!` | Records a mode switch on the session: the entry is appended to its record |
| `inside?` | Whether a path is beneath a root |
| `mode?` | Whether a value is one of the three modes |
| `modes` | The three modes this release knows |
| `default-mode` | The mode a session without a switch runs under |
| `start` | Starts a process under a resolved policy |
| `capabilities` | The constraint classes this backend declares |
| `wait` | Blocks until the confined process exits |

**The backend is chosen when the composition loads; a policy asking for a class no backend declares fails to resolve.**

**Why one component and not two.** A split into `eutopia-sandbox-policy` (resolve) and
`eutopia-sandbox` (establish) was considered and deferred: today the only consumer of a
resolution is the enforcement itself, so a second component would be a split nothing needs.
It becomes real when the file tools and the loop also read one policy; the component is then
renamed for what it serves.

## Scope

This document fixes `eutopia-sandbox`: the classes of constraint, what a policy resolution
produces, and what the component establishes. It does not define the byte format of a policy
file — that is the instance document — and it does not state what an agent may do, which is
in [Permission](permission.md).

## One answer, read twice

The same component both resolves a policy and establishes it, and the two halves stay
separate in the code: a resolution names no process, and a start takes a policy it did not
derive. **One resolution serves every enforcer**: a file tool writing a path, a terminal
running a command, and a program-to-tool executor all read the same resolved policy and
enforce it in their own dialect; none of them derives it again.

**A policy is not a constant.** The same tool receives a different answer in a development
instance and a production one, and a session may widen it for the duration of one task. All
of that is resolution.

**Today the enforcement is the only consumer of the resolution.** The file tools and the loop
do not read a policy yet; when they do, the resolution becomes a component of its own, named
for what it then serves.

## Four classes

The classes are independent: one tool needs only the first, another needs all four.

| Class | Constrains | Established with |
|:--|:--|:--|
| Filesystem | Which paths may be read and written | A mount namespace |
| Network | Whether a connection may be made, and to where | A network namespace |
| Process | Which other processes are visible; whether children may be created | A PID namespace |
| Resources | CPU time, memory, process count | A cgroup |

**A constraint is established before the program's first instruction runs.** A namespace
entered afterwards constrains nothing that already happened, and a process that opened a file
before its confinement began still holds the descriptor.

## What a resolution contains

```scheme
(sandbox-policy-resolve
  (session session-id)
  (workspace "/workspace/project"))
;; =>
(mode workspace-write)
(filesystem (root "/workspace/project")
            (read-only '("/usr" "/gnu/store"))
            (writable '("/workspace/project" "/tmp/build")))
(network host)
(process isolated)
(resources ((memory . "2GiB") (cpu-seconds . 600) (processes . 256)))
```

| Field | Values |
|:--|:--|
| `mode` | `read-only`, `workspace-write`, `danger-full-access` |
| `filesystem` | A root, the paths readable beneath it, the paths writable |
| `network` | `none`, `host` |
| `process` | `isolated`, `shared` |
| `resources` | A limit set, or `unbounded` |

**The default is `workspace-write`, `host`, `isolated`.** A deployment that wants a stricter
instance declares it in the policy component's config (`(mode read-only)` or `(network none)`),
and the declaration is visible in the instance document rather than implied by a tool's
identity. `danger-full-access` bypasses confinement entirely: the process is started as it was
written, and `process` becomes `shared`.

## Modes

**The mode governs filesystem confinement, and it has three values, the same three the
reference implementation uses.** A session's permission control is one of them.

| Mode | Filesystem | Process |
|:--|:--|:--|
| `read-only` | No path is writable | `isolated` |
| `workspace-write` | The workspace and the backend's temp area | `isolated` |
| `danger-full-access` | No confinement: the process is started as written | `shared` |

**A mode the composition does not know is refused when it loads.** A typo in a deployment's
config fails loud rather than silently running under the default.

## The session carries its mode

**A mode switch is one log-only entry on the session record, and the resolution folds the last
one.** `effective = last sandbox-mode entry ?? deployment default`; a session without an entry
runs under `mode` from the component's config. The entry is not a message the model reads: the
projection ignores its kind.

**A switch survives a restart, and two sessions never see each other's mode.** The entry is in
the session's own record, so replay reconstructs it; nothing outside the record mutates mode
state.

**`set-mode!` is the write path.** It validates the mode and appends the entry; a caller that
is not holding a session record is refused.

**Unresolved is not a fallback.** If a session's policy cannot be resolved — the workspace is
gone, the session is unknown — the answer is an error, not the default. A default reached by
accident is a boundary nobody chose.

## Membership, and how "inside" is measured

**A policy resolves a root; what counts as inside it is decided here, once, for every
enforcer.**

| Situation | Inside the root? |
|:--|:--|
| `<root>/src/main.scm` | Yes |
| `<root>` itself | Yes |
| `<root>-old/file` | **No** — a sibling whose name shares a prefix |
| `<root>/../secrets` | **No** — its canonical form is outside |
| A symlink beneath the root pointing outside | **No** — the target's canonical form decides |

**Prefix matching on a string is not the test.** `<root>-old` starts with `<root>` and is a
different directory. The test is whether the canonical form of the path is beneath the
canonical form of the root, which is why the workspace component resolves its root at
registration rather than leaving each comparison to recompute it.

**The symlink case is the one that gets forgotten.** A check performed on a path as written
follows no link; the operation the path names follows one. The boundary is measured on what the
operation will reach.

**This component is where that rule lives, and it is the only place it lives.**

## Enforcement

**`eutopia-sandbox` takes a resolved policy and a start request, and produces a process that
is constrained.** It does not parse a policy document and it does not consult a session; by
the time it runs, the answer exists.

```mermaid
sequenceDiagram
    participant T as Tool
    participant P as sandbox-policy
    participant S as sandbox
    participant K as Host kernel

    T->>P: what applies to this session here
    P-->>T: a resolved policy
    T->>S: start this program under it
    S->>K: namespaces, cgroup
    K-->>S: a constrained process
    S-->>T: a handle
```

**An error establishing a constraint prevents the start.** A process that could not enter the
namespace it was promised never runs, rather than running unconstrained. This is the one
place where "failed to be confined" and "not confined" must not be the same outcome.

**The mechanism is the host's.** Linux uses namespaces, cgroups and system calls it already
has. A host whose mechanism is not settled provides no confinement guarantee, and the harness
says so rather than substituting a predicate: the component reports that it cannot establish
the constraint.

## When a constraint is violated

| Situation | Result |
|:--|:--|
| A tool asks for a path the policy does not cover | Refused before any process exists |
| A running process crosses the boundary | The host refuses the operation; the process sees an error |
| A process exceeds a resource limit | The host terminates it; the caller receives the status |

**The third is the policy working.** A process killed for exceeding its memory limit is not a
harness failure; it is the constraint doing what it was asked. The caller sees a failed tool
call, indistinguishable from a program that failed on its own.

## Widening

**A policy may be widened for one operation, and widening is an act with a record.**

| Step | What happens |
|:--|:--|
| A tool needs what the policy denies | It reports the specific denial, not a general failure |
| The instance permits widening | A new resolution is produced for this operation |
| The instance requires a human | `eutopia-approval` is consulted first |

**A widening applies to one operation.** It does not change the session's resolution.

**The record names what was widened.** A log line saying "sandbox overridden" tells a reader
nothing; one naming the path and the reason tells them what to review.

## What these components guarantee

| Guarantee | Consequence |
|:--|:--|
| One resolution serves every enforcer | A file tool, a terminal and a PTC executor cannot disagree about the workspace |
| A constraint is established before the first instruction | Nothing runs unconfined and then becomes confined |
| A failure to confine prevents the start | "Could not confine" is never reported as "ran anyway" |
| Widening is per-operation and recorded | A temporary exception does not become the standing policy |
