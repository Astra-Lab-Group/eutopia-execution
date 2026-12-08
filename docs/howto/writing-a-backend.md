# Writing an execution backend for a new host

This guide is for someone bringing `eutopia-execution` up on a host the existing backend does
not serve. It states what a backend must provide, what it may refuse, and how it reports a
refusal.

## What the host must provide

| Capability | Used by | What is needed |
|:--|:--|:--|
| Program lookup | `eutopia-subprocess` | Readable directory listing of the declared search path |
| Process lifecycle | `eutopia-subprocess` | Start a program with an argument vector; wait for exit; send a signal; collect the exit status |
| Output capture | `eutopia-subprocess` | Three streams attached to the child, readable by the parent |
| Mount namespace | `eutopia-sandbox` | Bind a root, and mark paths read-only or writable |
| Network namespace | `eutopia-sandbox` | Remove network access, or keep loopback only |
| PID namespace | `eutopia-sandbox` | Isolate the process table |
| Resource limits | `eutopia-sandbox` | Cap memory, CPU time, and process count |

On Linux the last four are `unshare`, `bwrap` or equivalent, plus a cgroup. The contract does
not name them: the mechanism is the host's.

## What a backend declares

A backend declares which constraint classes it can establish. The declaration is read when the
composition loads, so a policy asking for network isolation on a host that cannot provide it
fails at the load rather than at the start.

| Declaration | Meaning |
|:--|:--|
| `filesystem` | The backend can establish a mount namespace and bind paths |
| `network` | It can remove or restrict network access |
| `process` | It can isolate the process table |
| `resources` | It can apply memory, CPU and process limits |

A backend that can do none of these is not an execution backend; it is `eutopia-subprocess`
with nothing to confine, and the deployment should run without `eutopia-sandbox` in the
composition rather than carry a component that refuses every constraint.

## What to do when a constraint cannot be established

**Report it, and let the start be prevented.**

```
(sandbox-start request policy)
;; => (error (constraint-unavailable 'network))
```

The rule the architecture states is that a failure to confine is never reported as having run
anyway. A backend that quietly skips a class it cannot establish turns the policy into a
suggestion.

This matters most for network. A host whose only isolation is a proxy environment variable has
not isolated the network: the process still holds a socket. In that case the backend declares
no `network` capability, and a policy asking for `network none` fails to resolve.

## Checking a backend

The three checks below catch the failures that a smoke test misses.

1. **A refused constraint prevents the start.** Ask for `network none` on a host without the
   capability; confirm no process exists afterwards.
2. **The canonical form decides membership, not the written path.** Put a symlink under the
   root pointing outside, and confirm the read is refused.
3. **Unloading stops what it started.** Start a long-running program, unload the component, and
   confirm the process is gone rather than reparented.

## Guix

A backend that shells out to `bwrap` or `unshare` declares those as inputs in `guix.scm`, so a
deployment gets them from the same channel as everything else rather than from the host's
`/usr/bin`.
