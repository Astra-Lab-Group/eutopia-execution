# eutopia-execution

[English](README.md) | 中文

启动一个程序、约束它、判定它是否被允许运行，以及解析它所需的凭证。

## 这个仓库是什么

六个组件，位于「一个工具请求某事」与「操作系统执行它」之间：

| 组件 | 职责 |
|:--|:--|
| `eutopia-subprocess` | 以程序与其参数启动，并拥有它的生命周期 |
| `eutopia-sandbox` | 建立一个进程运行于其下的约束 |
| `eutopia-sandbox-policy` | 解析这个会话、在这个工作区里被允许触达什么 |
| `eutopia-permission` | 在一个操作开始之前判定它是否被允许 |
| `eutopia-credentials` | 把一个凭证引用解析成一个值 |
| `eutopia-approval` | 在有后果的操作之前询问人 |

**组件是一个 Guix 包；仓库是源码所在。** 本仓库导出六个独立安装、独立版本、独立替换的包。

## 按这个顺序读

| 文档 | 陈述什么 |
|:--|:--|
| [进程](docs/process.zh.md) | 启动一个程序意味着什么，以及这个组件拒绝解释什么 |
| [约束](docs/confinement.zh.md) | 四类约束，以及为什么一个答案服务于多个执行者 |
| [权限](docs/permission.zh.md) | 先于启动的那次判定 |
| [凭证](docs/credentials.zh.md) | 引用、解析与轮换 |
| [审批](docs/approval.zh.md) | 询问人，以及失败时关闭 |

## 依据

本仓库实现的实现在 [Eutopia 的体系结构](https://github.com/Astra-Lab-Group/eutopia)中，
处于层与边界的粒度。本仓库陈述组件的契约；两者不一致时，以体系结构为准。

**隔离活在操作系统里。** 一个拒绝 `system` 的 Scheme 谓词，由它所约束的进程编写、由与其他
一切相同的工具编辑、约束的是调用路径而不是能力。这里没有任何东西把安全边界带进语言。

## 构建与检查

```
guix shell -D -f guix.scm -- make check
```

## 许可证

AGPL-3.0-or-later，见 [LICENSE](LICENSE)。
