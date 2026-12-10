# Process

English | [中文](process.zh.md)

Starting a program, handing it input, reading its output, and ending its life.

`eutopia-subprocess` is a component. Its shape — the four exports, the service read by key,
state owned by the instance — is the component contract in the core repository, under
Assembly, §What a component is.

## The service

**The component publishes the key `eutopia-subprocess`.**

| Operation | Answers |
|:--|:--|
| `start` | Starts a program and returns a handle |
| `wait` | Blocks until the process exits |
| `stop` | Stops a running process |
| `exited?` | Whether the handle has finished |
| `status` | How the process ended |

**A handle is a value the caller holds; the component keeps no process of its own.**

## Scope

This document fixes `eutopia-subprocess`: what a caller gives it, what it returns, and what
it refuses to interpret. It does not state how a command is spelled — that belongs to the
tool asking for the process — and it does not state what constraints a process runs under,
which is in [Confinement](confinement.md).

## A program and its arguments

**A start is a program, an argument vector, and an environment.** No shell, no string
parsing, no globbing, no quoting rules.

```scheme
(subprocess-start
  (program "rg")
  (arguments '("--line-number" "pattern" "src/"))
  (environment '((PATH . "/usr/bin:/bin")))
  (working-directory "/workspace/project")
  (stdio 'captured))
```

| Field | Meaning |
|:--|:--|
| `program` | An executable name, resolved by the rules in §Resolution |
| `arguments` | A list of strings, passed as-is |
| `environment` | The complete environment, not a delta |
| `working-directory` | Where the process starts |
| `stdio` | `captured`, `inherited`, or a handle for each of the three streams |

**The environment is complete, not a delta.** A caller names every variable the process sees.

**Arguments are already split.** A caller that has a line of text and wants a shell runs a
shell — `(program "sh") (arguments ("-c" the-line))` — and that decision is visible at the
call site rather than inside this component.

## What this component does not do

| Not this component's | Whose |
|:--|:--|
| Interpreting a command line | The tool that built the argument vector |
| Deciding whether the program may run | `eutopia-permission` |
| Deciding what the program may reach | `eutopia-sandbox-policy`, enforced by `eutopia-sandbox` |
| A deadline | The caller, which can stop the process it holds |
| Framing a protocol over stdio | The caller, which reads the stream |
| Deciding a terminal is ready | The caller, which knows what it is waiting for |
| Presenting output | The interface |

**There is no timeout argument.** A deadline is the caller's policy; the caller holds the
handle and can stop the process.

**There is no shell-string entry point.** A caller with a string runs a shell explicitly:
`(program "sh") (arguments ("-c" the-line))`.

## Resolution

**A program name is resolved against an explicit search path, not against this process's
`PATH`.** The search path comes from the instance document.

| Situation | Result |
|:--|:--|
| The name contains a `/` | Used as a path, resolved relative to the working directory |
| The name is bare | Searched in the declared path, in order |
| Not found | An error naming the searched path, before any process exists |
| Found but not executable | An error distinguishing this from not found |

**"Not found" and "not executable" are separate errors.** The first is usually a missing
dependency; the second a packaging mistake.

## The handle

A start returns a handle, and the handle is the only way to act on the process.

| Operation | Effect |
|:--|:--|
| `(subprocess-wait handle)` | Blocks until exit; returns the status |
| `(subprocess-stop handle signal)` | Sends a signal; no-op if already exited |
| `(subprocess-exited? handle)` | Whether it has exited |
| `(subprocess-status handle)` | The status, or `#f` while running |

**Waiting is idempotent.** A second wait on an exited process returns the same status rather
than an error, because a caller that waited in one branch and again in a cleanup path is
describing one event twice, not making two mistakes.

**A handle outlives the component that created it.** If `eutopia-subprocess` unloads while a
process runs, the process is stopped — a process whose owner is gone has nobody to read its
output or reap it. The handle then reports its final status; it does not become invalid.

## Output

| Mode | What the caller receives |
|:--|:--|
| `captured` | A stream per stream, and an accumulating buffer bounded by the policy |
| `inherited` | The harness's own streams; nothing is captured |
| `handle` | A port per stream, unbuffered |

**Capture is bounded.** A process that writes without limit fills a buffer; an unbounded
capture turns a runaway program into a harness that dies of memory exhaustion. The bound is
a policy value, and reaching it truncates the capture while the process keeps running.

**Truncation is reported.** The result says the output was truncated and by how much, so a
caller can tell "the program printed nothing" from "the program printed more than was kept".

## Exit

**A non-zero exit is not an error of this component.** It is a result: the program ran and
returned status. The caller decides what a status means.

| Outcome | Reported as |
|:--|:--|
| The program exited normally | Status is its exit code |
| The program was killed by a signal | Status carries the signal |
| The program could not be started | An error before any process existed |
| The program could not be reaped | An error, with the handle left unusable |

**The first two are results and the last two are errors**, and the difference is whether a
process existed. That boundary is what lets a tool distinguish "rg found nothing" (exit 1)
from "rg is not installed".

## What this component guarantees

| Guarantee | Consequence |
|:--|:--|
| No shell interpretation | An argument is a value, not a fragment of a command line |
| The environment is complete | A process's behaviour does not depend on how the harness started |
| A failed start creates no process | There is nothing to stop or reap |
| Waiting is idempotent | Cleanup after a wait is not a second wait |
| Unloading stops what it started | No orphan keeps writing to a stream nobody reads |
