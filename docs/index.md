# Entry page. mkdocs requires an index; the content lives in the contracts.

# eutopia-execution

English | [中文](index.zh.md)

Six components between a tool asking for something and the operating system doing it.

| Component | Contract |
|:--|:--|
| `eutopia-subprocess` | [Process](process.md) |
| `eutopia-sandbox` | [Confinement](confinement.md) |
| `eutopia-sandbox-policy` | [Confinement](confinement.md) |
| `eutopia-permission` | [Permission](permission.md) |
| `eutopia-credentials` | [Credentials](credentials.md) |
| `eutopia-approval` | [Approval](approval.md) |

**Isolation lives in the operating system.** Nothing here takes a security boundary into the
language, and a failure to confine is never reported as having run anyway.

The design this implements is [Eutopia's architecture](https://github.com/Astra-Lab-Group/eutopia).
