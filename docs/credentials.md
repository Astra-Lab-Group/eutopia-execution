# Credentials

English | [中文](credentials.zh.md)

A reference in configuration, a value held elsewhere, and resolution at the moment of use.

## Scope

This document fixes `eutopia-credentials`: what a reference is, how it resolves, and what a
component that holds values must not do. It does not state how a credential nobody can supply
from configuration is obtained — that needs a conversation with a person, and it belongs to
`eutopia-security`.

## A reference, not a value

**Configuration names a credential; it never contains one.**

```scheme
(llm (config (provider deepseek)
             (api-key (credential-ref "deepseek/api-key"))))
```

| Where | What it holds |
|:--|:--|
| The instance document | A reference: a scope and an identifier |
| The backend | The value, in whatever store the deployment chose |
| The resolving component | The value, for the duration of one operation |

**A configuration file is read, diffed, reviewed and often committed.** A value in it is a
value in every one of those places. A reference is the name of a thing, and the name is safe
to write down.

**The same reference resolves to different values in different deployments.** That is the
point: an instance document is portable, and what it names is supplied by whoever operates it.

## Resolution

```mermaid
sequenceDiagram
    participant C as component
    participant R as credentials
    participant B as backend

    C->>R: resolve(deepseek/api-key)
    R->>B: read scope deepseek, id api-key
    B-->>R: value
    R-->>C: value, plus a revision
```

**Resolution happens per operation, not per start.** A component that cached a value at load
time would keep using a rotated credential until it restarted; a component that resolves each
time picks up the new value on the next call.

**Resolution may fail, and failure is an error.** A missing credential is reported as missing,
naming the reference, before the operation it was for begins. A component that proceeded with
an empty value would produce a provider error that reads like a wrong key.

**A resolved value is not logged, not recorded, and not returned in an error.** A message that
echoes the value it failed to use turns every log into a secret store.

## The backend seam

**The store belongs to the deployment.** This component defines how a value is asked for; a
backend decides where it lives.

| Backend | Suits |
|:--|:--|
| An environment variable | A container, a CI job |
| A file with restricted permissions | A single host |
| A password manager's CLI | A workstation |
| A secret manager's API | A fleet |

**A backend failure is reported as a backend failure.** A component that could not reach its
secret manager and a component whose reference does not exist are different problems with
different fixes, and one message for both sends the operator to the wrong place.

## Revision and rotation

**A resolution carries a revision.** The backend reports which version it served, and the
value carries it forward.

**Rotation needs no restart.** The next resolution returns the new value; a component still
holding an old one is holding it for one operation only, because that is how long a resolution
lasts.

**A failed rotation is visible.** If the new value does not work, the failure appears on the
next operation rather than at the moment of rotation — which is why the revision is reported:
an operator comparing a failure's revision with the one they installed can tell whether the
rotation took.

## What a holder must not do

| Never | Because |
|:--|:--|
| Write a value into the instance document | A file read, diffed and committed |
| Return a value in an error message | A log becomes a secret store |
| Pass a value to a subprocess environment by default | A process's environment is readable by its children |
| Keep a value after the operation it was for | An operation is the unit a resolution is valid for |

**A credential reaching a subprocess is an explicit act.** A tool that needs one names it in
its start request, and the caller of `eutopia-subprocess` supplies a complete environment. It
does not happen as a side effect of resolution.

## What this component guarantees

| Guarantee | Consequence |
|:--|:--|
| Configuration holds references | An instance document is portable and safe to commit |
| Resolution is per operation | A rotated credential takes effect without a restart |
| Failure names the reference | A missing credential is distinguishable from a wrong one |
| A value never reaches a log | An operator can read the logs |
