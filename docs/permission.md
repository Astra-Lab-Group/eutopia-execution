# Permission

English | [中文](permission.zh.md)

The decision that precedes a start, and the policy it reads.

## Scope

This document fixes `eutopia-permission`: what a decision is asked, what it answers, and what
it never does. It does not state how a process is confined, which is in
[Confinement](confinement.md), and it does not state how a credential is obtained, which is
in [Credentials](credentials.md).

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

**The answer is a value, not an exception.** A caller asks a question and receives an answer;
a refused operation is a normal outcome, and a caller that had to catch an error would treat
a policy decision as a fault.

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
| Obtaining a credential | `eutopia-credentials` |

**A decision creates no process and opens no file.** It is a question about a proposal. A
component that also performed the operation would be unable to answer about an operation it
had already begun.

**A decision is not a constraint.** Permission says no before the start; confinement makes a
later attempt fail. A tool that respected only the first would be unconfined the moment it
was written incorrectly, which is why the second exists and is not optional.

## The policy it reads

**Permission reads the resolved policy; it does not hold a second copy of it.** What a
session may reach is decided once, by `eutopia-sandbox-policy`, and both the decision and the
enforcement read that answer.

**Two policies would be two boundaries**, and they would disagree exactly when it mattered: a
permission check that allowed a path the sandbox refused produces a tool call that fails for
a reason nobody predicted.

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

**A policy names what is allowed, not what is denied.** A deny-list would allow everything
not yet thought of, and the things not yet thought of are the ones that matter.

## What this component guarantees

| Guarantee | Consequence |
|:--|:--|
| A decision is a value | A refusal is an outcome, not a fault |
| A refusal names its rule | A caller can say why, to a model and to a person |
| One policy, read twice | The decision and the enforcement cannot disagree |
| No policy means no permission | An unconfigured component is closed, not open |
