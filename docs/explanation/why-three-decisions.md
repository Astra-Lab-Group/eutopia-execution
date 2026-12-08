# Why a start is three decisions

Three components stand between a tool that wants something and the operating system doing it:
`eutopia-permission` answers whether the operation may happen at all, `eutopia-sandbox-policy`
resolves what a process in this workspace may reach, and `eutopia-subprocess` starts it. A
reader meeting these for the first time asks why the first two are not one component, and why
either is not a flag on the third.

## They are asked at different times, and answer different questions

A refusal and a constraint are not two strengths of one check:

| Component | Moment | Answer |
|:--|:--|:--|
| `eutopia-permission` | before anything exists | "may this operation happen" |
| `eutopia-sandbox-policy` | before anything exists | "what may a process here reach" |
| `eutopia-sandbox` | at the start | the namespace and cgroup a process is put in |
| `eutopia-subprocess` | the start itself | the running process |

A permission decision is a statement about a proposal: nothing is created, and the answer is a
value. A constraint is a fact about a process that will exist: it is established by the host
before the process's first instruction, and a failure to establish it prevents the start
rather than allowing an unconstrained run.

A single component that both refused and confined would have to run before it knew what it was
confining, or confine before it had decided. The ordering is what makes the two separable.

## One answer, read twice

The decision and the enforcement read the *same resolved policy*. That is the reason
`eutopia-sandbox-policy` is a component rather than a field of `eutopia-sandbox`: a file tool
writing a path, a terminal running a command, and a program-to-tool executor all need to know
what "outside the workspace" means, and if each derived it they would eventually disagree.

The alternative — enriching `sandbox`'s configuration with the policy — fails because the
policy is not one number. It is a working directory, a set of readable paths, a network mode,
a process mode and a resource limit set, resolved per session; every enforcer would have to
grow its own resolver to read it.

## Credentials are not here

A tool that needs a credential receives a value, and where that value comes from is not this
repository's question. The harness holds its own credentials under `eutopia-keyring` in the
security repository; an agent looking one up uses `tool-credential` in the tools repository.
Neither is a component here, because this repository's subject is what happens to a process,
and a credential is a value that reaches a process only when a caller puts it in an explicit
environment.

The consequence is that `eutopia-execution` has no store, no key, and no cache. A reader
looking for where a secret lives will not find it here, and that is the boundary working.

## A job is not a process

`eutopia-jobs` sits here because it owns work that outlives the call that started it, and that
is the same subject: something is running, and this repository owns its lifetime. A job may run
work that starts no process at all — indexing, polling, a long conversion — which is why it is
not a mode of `eutopia-subprocess`. Conversely, a process may run with no job behind it, when a
caller waits for it in the same call that started it.

What both share is the same obligation: whoever started something can find out how it ended,
and unloading stops what is still running instead of leaking it.
