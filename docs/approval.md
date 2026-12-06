# Approval

English | [中文](approval.zh.md)

Asking a human before an operation with consequences, and what happens when nobody answers.

## Scope

This document fixes `eutopia-approval`: what a request contains, what an answer means, and the
behaviour when the answer never arrives. It does not define the interface that renders a
request — that is a shell's — and it does not decide whether an operation is permitted, which
is in [Permission](permission.md).

## An approval is a request, not a question

**An approval request names the operation, what it will do, and what the answer allows.**

```scheme
(approval-request
  (operation 'run-command)
  (consequence "Delete 412 files under /workspace/project/build")
  (options '(allow-once allow-always refuse)))
```

| Field | Why it is there |
|:--|:--|
| `operation` | Identifies the class, so "always" can attach to it |
| `consequence` | What the human is agreeing to, in words they can judge |
| `options` | What answers are possible, so a surface renders the right buttons |

**A consequence is stated, not implied.** "Run a command?" asks a human to approve something
they cannot see. A request that says what the command will do is one a human can answer.

**An approval is not a question.** "Which file did you mean?" is a question, belongs to a
tool, and has no notion of permission. Approval is about whether to proceed; conflating the
two produces a component that cannot refuse.

## What an answer means

| Answer | Effect |
|:--|:--|
| `allow-once` | This operation proceeds; the next one asks again |
| `allow-always` | This operation class proceeds without asking until the grant is revoked |
| `refuse` | The operation does not proceed |

**A grant applies to the operation class, never to everything.** `allow-always` for
`run-command` does not allow writing a file. A grant that widened itself would be a policy
change made by a button.

**A grant is scoped to the session unless the deployment says otherwise.** A deployment-wide
grant is a policy decision, and a decision made by pressing a button in one session is not
that.

**`allow-always` is recorded where the deployment can find it.** A grant nobody can list is a
grant nobody can revoke, and a permission that only accumulates is a permission that decays.

## When nobody answers

**A missing answerer fails closed.** If no surface is attached — a headless run, a disconnected
client, a timeout — the operation is refused.

| Situation | Result |
|:--|:--|
| No surface is attached | Refused, reason names the absence |
| The surface accepts and never answers | Refused on timeout |
| The surface is disconnected mid-request | Refused |
| The operation is cancelled while waiting | Refused |

**Fail-closed is the only defensible default.** An approval component that proceeded by
default when nobody was listening would be a component that could be disabled by not
answering — and unattended operation is exactly when the consequential operations happen.

**A refusal due to a missing answerer is distinguishable from a human's refusal.** The first
is an operational fact (nobody was there); the second is a decision. A caller that treated
them alike would retry the first and argue with the second.

## What an approval is not

| Not approval | Whose |
|:--|:--|
| Whether the policy allows the operation | `eutopia-permission` |
| Whether the peer may call the method | `eutopia-security` |
| Whether the path is inside the workspace | `eutopia-sandbox-policy` |
| A tool asking the user a clarifying question | The tool |

**Approval is the last of these checks, not the first.** A request that the policy already
refuses is refused without asking a human; asking someone to authorize what the rules forbid
teaches them that the prompt is noise.

## Cancellation

**A cancelled operation cancels its approval.** The surface is told, so it can stop rendering
a request nobody is waiting for.

**An answer that arrives after cancellation is discarded, and the surface is told.** Applying
it would grant permission for an operation that no longer exists; ignoring it silently would
leave a human believing they approved something.

## What this component guarantees

| Guarantee | Consequence |
|:--|:--|
| A request states its consequence | A human can judge what they are agreeing to |
| A grant is scoped to an operation class | One approval does not widen into everything |
| No answerer means refusal | Unattended operation cannot bypass the gate |
| Missing answerer and refusal are distinguishable | A caller retries one and not the other |
| A late answer does not apply | A grant never attaches to an operation that ended |
