# 入口页。mkdocs 需要一个 index；内容在契约文档里。

[English](index.md) | 中文

六个组件，位于「一个工具请求某事」与「操作系统执行它」之间。

| 组件 | 契约 |
|:--|:--|
| `eutopia-subprocess` | [进程](process.zh.md) |
| `eutopia-sandbox` | [约束](confinement.zh.md) |
| `eutopia-sandbox-policy` | [约束](confinement.zh.md) |
| `eutopia-permission` | [权限](permission.zh.md) |
| `eutopia-credentials` | [凭证](credentials.zh.md) |
| `eutopia-approval` | [审批](approval.zh.md) |

**隔离活在操作系统里。** 这里没有任何东西把安全边界带进语言，而一次失败的约束永远不会被
报告成「照常运行了」。

本仓库实现的实现在 [Eutopia 的体系结构](https://github.com/Astra-Lab-Group/eutopia)中。
