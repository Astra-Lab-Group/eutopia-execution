# Jobs

English | [中文](jobs.zh.md)

Work that outlives the call that started it.

## Scope

This document fixes `eutopia-jobs`: what a job is, the four operations over one, and what a
job owes its submitter after the submitter is gone. It does not state how a process is
started, which is in [Process](process.md), and it does not state what a job may reach,
which is in [Confinement](confinement.md).

## A job is a handle to work that has not finished

**A job is submitted with the work to perform, and is referred to afterwards by an identity
the submitter keeps.**

```scheme
(jobs-submit
  (work (lambda (report) (do-something report)))
  (label "index the repository"))
;; => job-id
```

| Field | Meaning |
|:--|:--|
| `work` | What to run; it reports progress and its result through the handle it is given |
| `label` | What a person reads when listing jobs; it names the work, not the caller |

**A job is not a process.** A job may run work that starts no process, and a process may run
without a job. The two are related when a job's work starts something, and that relation is
the work's to establish.

**A job is not an agent.** Delegating a task to another agent belongs to `eutopia-delegation`,
and the agent so created has its own session and its own record. A job has neither.

## The four operations

| Operation | Effect |
|:--|:--|
| `(jobs-submit work label)` | Starts the work; returns the job's identity |
| `(jobs-query job-id)` | The job's state and, once finished, its result |
| `(jobs-cancel job-id)` | Asks the work to stop; no-op on a finished job |
| `(jobs-collect job-id)` | Blocks until the job finishes; returns its result |
| `(jobs-list session)` | The jobs that session owns, newest first |

**Querying is not waiting.** `jobs-query` answers with the state as it stands now, so a caller
that polls may report progress; `jobs-collect` is the one that blocks.

**Cancelling is a request, not a fact.** The work learns it was cancelled through the handle
it was given, and stops when it reaches a point where stopping is safe. A job whose work
ignores the request keeps running, and `jobs-cancel` does not pretend otherwise.

**Collecting a finished job is idempotent.** A second collect returns the same result rather
than an error, because a caller that collected in one branch and again during cleanup is
describing one event twice.

## Listing: a job has an owner, and the owner is a session

**A job is submitted by a session, and that session is what a surface lists it under.**

```scheme
(jobs-submit (work (lambda (report) (do-something report)))
             (label "index the repository")
             (session "s-42"))
;; => job-id
```

**`session` is optional, and it is a label on the registry, not an entry in the record.** A job
still has no session record and writes nothing to one — that has not changed (see §What this
component does not do). The owner says which session the job is listed under, the way `owner`
does in a registry of processes; it is not a claim that the session recorded the work.

**`jobs-list` answers the jobs one session owns, newest first.** It is a roster, not a query:
`jobs-query` needs an identity the caller already holds, and a surface that wants to show
what is running does not hold one.

**A job with no owner is listed by nobody.** A session's list is what that session owns, and
an unowned job is not owned by it. There is no "all jobs" listing and no cross-session
roster: a job's owner is the only way it reaches a surface, and a caller that starts work
without naming a session has kept the identity for itself. The alternative — showing
unowned jobs to every session — would put work nobody asked that session about into its
list, and a list that shows what a session did not start cannot be trusted to show what it
did.

**A job that has finished stays in the list while its record is held.** `jobs-list` reports
what the registry holds, including finished jobs whose result has not been collected; a
surface that shows only running work filters by `state` itself. The list carries the same
fields `jobs-query` answers, so a surface does not join a second roster.

## What a finished job reports

| Outcome | Reported as |
|:--|:--|
| The work returned | Its value |
| The work raised | The error it raised, with the job's identity |
| The work was cancelled and stopped | Cancelled, distinguishable from a failure |
| The job was never started | An error from `jobs-submit`, before any identity exists |

**A cancelled job is not a failed job.** The first is an answer to a request the submitter
made; the second is the work reporting that it could not do what it was asked.

## The result is held until it is collected

**A job's result stays available until it is collected or the component unloads.**

**An uncollected result is not silently discarded.** A caller that submits work and reads its
result an hour later is describing one job, not losing one.

**Unloading stops what it started and reports what it had.** A job that was running when the
component unloaded is cancelled, and the reason names the unload — a submitter reading the
result afterwards learns why the work stopped rather than inferring it.

## What this component does not do

| Not this component's | Whose |
|:--|:--|
| Running a program | `eutopia-subprocess` |
| Deciding whether the work may run | `eutopia-permission` |
| Constraining what the work reaches | `eutopia-sandbox` |
| Recording what the work did | `eutopia-session` |
| Keeping a job across a restart | The submitter, which holds the identity |

**A job does not survive the component.** A job is work in this process; a submitter that
needs work to survive a restart keeps the record of what it asked for, and submits again.

## What this component guarantees

| Guarantee | Consequence |
|:--|:--|
| A job has an identity the submitter holds | Work is referred to, not waited on |
| Querying does not block | Progress can be reported while work runs |
| Cancelling is a request, and says so | A refusal to stop is visible rather than assumed |
| A result is held until collected | Submitting and collecting are separate acts |
| Unloading reports why work stopped | A missing result is explained, not inferred |
