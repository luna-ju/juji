# 本地验证边界

执行环境为 Windows，未安装 Swift/Xcode，无容器或 iOS 设备连接。

- Verify-Source.ps1 检查 35 项源文件结构、Bundle ID、工程测试目标隔离、XML/资源 JSON 及恢复/录屏配置；结果见 source-checks.txt。括号平衡不等于 Swift 语法或类型检查。
- 将 workflow 中 5 个 run 脚本按 YAML 缩进提取，使用本地 Git Bash 的 bash -n 检查；结果见 workflow-shell-checks.txt。没有执行其中的构建、网络上传或发布命令，也未验证 GitHub runner 的实际环境。
- 对比原始 ZIP 与工作源码，执行 git diff --no-index --check；仅检查改动格式，不代表功能验证。
- 单元测试 21 条、UI 测试 4 条是待执行源码数量；本地 XCTest 执行数量为 0。

以上脚本/文档均未加入 Xcode App Sources 或资源，不进入正式 IPA。Luna 仍须用 Xcode 构建与运行 XCTest；设备验收项目见修改说明。
