# Lyrika 开发协作

本页记录 Lyrika 的规格查找、验证和任务交接约定。

## 查阅规格

实现或审查工单时，先读工单，再查对应的本地 PRD 或 Spec。独立 worktree 缺少私有文档时，运行 `git rev-parse --path-format=absolute --git-common-dir`。在本项目的普通克隆中，输出的 `.git` 的父目录是原仓库，从那里打开 `docs/01-PRD.md` 或按 `AGENTS.md` 的规格索引找到相关章节。交接时给出章节号或本地路径。

提交包含文档的变更前，在 Git Bash、WSL 或 macOS 运行 `bash .github/scripts/check-public-docs.sh` 检查 Git 暂存区。`docs/` 中允许跟踪的文件是 [Windows 自签安装指南](docs/Windows-Unsigned-IPA-Self-Signing.md)。核心 CI 也会执行同一检查。

## 验证改动

- 核心 Swift 改动使用 [核心测试工作流](.github/workflows/core-tests.yml) 中的 SwiftPM 命令。
- iOS App、扩展、项目配置或资源改动有了首个可验证提交后，尽早用 `integration/**` 分支运行 [模拟器检查](.github/workflows/playback-ui-fixtures.yml)和 [未签名归档](.github/workflows/ios-build-ipa.yml)。两项工作流也支持手动触发。
- 用 [PR 模板](.github/pull_request_template.md)记录实现提交、自动化结果和真机验收状态。设备环境未就绪时，继续跑可用的自动化检查，并记录待验收的设备场景。

## 交接并行工单

委派时注明基线和各自负责的文件或接口。每个可独立验证的切片完成后，在分配的工作树中保存本地提交。暂停或交接时，留下工单、工作树、最新提交 SHA、已跑检查和下一步。尚有未提交改动时，列出相应文件。涉及共享接线时，附调用方及接口签名。
