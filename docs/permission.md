# Permission

English | [中文](permission.zh.md)

The decision that precedes a start, and the policy it reads.

`eutopia-permission` is a component. Its shape — the four exports, the service read by key,
state owned by the instance — is the component contract in the core repository, under
Assembly, §What a component is.

## The service

**The component publishes the key `eutopia-permission`.**

| Operation | Answers |
|:--|:--|
| `decide` | Answers allowed or refused, with the rule that decided |

**A decision creates no process and opens no file; the component holds nothing.**

## Scope

This document fixes `eutopia-permission`: what a decision is asked, what it answers, and what
it never does. It does not state how a process is confined, which is in
[Confinement](confinement.md), and it does not state what a credential is, which is
`eutopia-keyring` in the security repository.

## A decision is about one operation

**A permission decision names an operation, a subject and a workspace, and answers allowed or
refused.**

```scheme
(permission-decide
  (operation 'write-file)
  (subject "/workspace/project/src/main.scm")
  (session session-id))
;; => (allowed) | (refused reason)
```

**The answer is a value, not an exception.** A refused operation is a normal outcome.

**A refusal carries a reason that names the rule.** `(refused (rule workspace-write) (subject
"/etc/passwd"))` lets a caller explain itself to a model and to a human. `(refused)` alone
produces the message "operation not permitted", which tells nobody anything.

## What it does not do

| Not this component's | Whose |
|:--|:--|
| Establishing a namespace | `eutopia-sandbox` |
| Deciding what a session's policy is | `eutopia-sandbox-policy` |
| Starting a process | `eutopia-subprocess` |
| Asking a human | `eutopia-approval` |
| Resolving or obtaining a credential | `eutopia-keyring` |

**A decision creates no process and opens no file.** It is a question about a proposal.

**A decision is not a constraint.** Permission says no before the start; confinement makes a
later attempt fail. Both are required.

## The policy it reads

**Permission reads the resolved policy; it does not hold a second copy of it.** What a
session may reach is decided once, by `eutopia-sandbox-policy`, and both the decision and the
enforcement read that answer.

**One policy is read by both the decision and the enforcement.**

## A decision is read off the resolution

**A resolution has fields; a decision reads the one the operation is about.** The operation
names what the agent is about to do, the subject what it would do it to; the session and the
workspace pick the resolution (`confinement.md` §What a resolution contains).

| Operation | Subject | Field read | Refused when |
|:--|:--|:--|:--|
| `write-file`, `edit-file`, `patch-file` | a path | `filesystem`: the `writable` list | no `writable` entry contains the path |
| `read-file` | a path | `filesystem`: `root` and the `read-only` list | no entry contains the path |
| `run-command` | a program | `process`: `isolated` | the resolution does not confine the process |
| `connect` | a host | `network` | the network is `none` |

**Membership is one rule, and it is confinement's.** "Beneath a root" is `confinement.md`
§Membership — the canonical path beneath the canonical root — and permission asks it rather
than deriving a second answer.

**The rule a refusal names is the field it read.** `(refused (rule workspace-write) (subject
"/etc/passwd"))` names the mode whose `writable` list did not cover the path. There is no
rule table of this component's own, to keep in step with the resolution by hand.

**A decision is the resolution, read; it is not a second resolution.** A component that held
its own rules would be a second boundary, and the two would disagree exactly when it
mattered.

**An operation no field covers is refused** (`not-covered`): permission allows what the
policy names, and a proposal the resolution says nothing about is not one of them.

## Where a decision is asked

| Caller | Question |
|:--|:--|
| A tool, before it acts | May I write this path |
| A tool executor, before it runs | May this program start |
| A protocol surface, before it dispatches | May this peer call this method |

**The third is not a permission decision.** Which peer may call which method is an access
question, and it belongs to `eutopia-security`. Permission is about what an agent does; access
is about who is asking.

## Defaults

**No policy means no permission.** A component whose configuration names no policy refuses
every operation it is asked about, rather than allowing what it does not understand.

**A policy names what is allowed, not what is denied.**

## What this component guarantees

| Guarantee | Consequence |
|:--|:--|
| A decision is a value | A refusal is an outcome, not a fault |
| A refusal names its rule | A caller can say why, to a model and to a person |
| One policy, read twice | The decision and the enforcement cannot disagree |
| No policy means no permission | An unconfigured component is closed, not open |
