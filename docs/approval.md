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

## The chain

**A decision is a chain of sources, each answering `allow`, `deny` or `ask`.**

| Answer | Effect |
|:--|:--|
| `allow` | This source permits the operation; the chain stops |
| `deny` | This source refuses it; the chain stops |
| `ask` | Abstention: the source declines to decide and the next source is consulted |

**`ask` is first-class abstention, never an error and never an implicit allow.** A source
that throws, times out, or answers anything outside the three abstains.

**An exhausted chain asks the answerer; with no answerer it denies.** "Uncertainty is never
permission": the chain falls back to the human when it has one, and to a refusal when it does
not.

**A source is a value, not a component.** Which rule catalogue or model decides is the
deployment's configuration; a provider is a value of `config`.

**The harness owns the options and re-checks every answer's shape.** A model cannot invent a
decision the harness did not offer.

## What an answer means

| Answer | Effect |
|:--|:--|
| `allow-once` | This operation proceeds; the next one asks again |
| `allow-always` | This operation class proceeds without asking until the grant is revoked |
| `refuse` | The operation does not proceed |

**A grant applies to the operation class, never to everything.** `allow-always` for
`run-command` does not allow writing a file.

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

**A missing answer is a refusal.** Unattended operation is when the consequential operations
happen.

**A refusal due to a missing answerer is distinguishable from a human's refusal.** The first
is an operational fact; the second is a decision.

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

## When an approval is asked for

**An approval is asked for an operation with a consequence, after the policy has allowed
it.** The order is fixed: `eutopia-permission` first (a proposal the policy refuses is
refused without asking anybody), `eutopia-approval` second, then the start.

**Which operations have a consequence is the deployment's declaration, not a constant of
the tool.** A deployment states it (a config value of the approval component: an operation
class, a list of them, or a category such as "any op that writes outside its declared
paths"); a deployment that names none asks a human for nothing, and a tool is not the
place that decides.

**What the deployment leaves unnamed has no human in it.** A tool that asks on its own
initiative is an approval prompt somebody did not configure, and a prompt nobody
configured is the one that teaches people to press "allow" without reading. The tool calls
the approval service and the service answers whether the deployment asked for a human; the
tool does not pick the operation class to ask about by itself.

**Widening is one such operation.** A widening that the instance says requires a human is
an approval request whose consequence names what will be widened
(`confinement.md` §Widening).

**A grant is per operation class and per session unless the deployment says otherwise**
(a machine grant is recorded under the deployment's home). The same status, the same
options, and the same fail-closed rule apply to every request: no answerer means refused.

## Cancellation

**A cancelled operation cancels its approval.** The surface is told, so it can stop rendering
a request nobody is waiting for.

**An answer that arrives after cancellation is discarded, and the surface is told.**

## What this component guarantees

| Guarantee | Consequence |
|:--|:--|
| A request states its consequence | A human can judge what they are agreeing to |
| A grant is scoped to an operation class | One approval does not widen into everything |
| No answerer means refusal | Unattended operation cannot bypass the gate |
| Missing answerer and refusal are distinguishable | A caller retries one and not the other |
| A late answer does not apply | A grant never attaches to an operation that ended |
