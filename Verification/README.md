# 本地检查边界

Windows 无 Swift/Xcode 或 iOS 设备。自动测试已关闭，用户实测为准。

Verify-Source.ps1 仅检查文件、工程引用、版本/Bundle ID、XML/JSON、构建配置和探测记录；结果见 source-checks.txt。不是 XCTest、不执行 App，也不证明 Swift 编译。

Codemagic 两段脚本仅经 Git Bash bash -n 语法检查，提取文件为 codemagic-script-1.sh、codemagic-script-2.sh；没有执行脚本中的命令。workflow-shell-checks.txt 为实际输出。

catalog-probes.json 是上一轮九源全失败的原始网络记录，未重写为成功；本轮未重新运行网络探测。接口、许可证、最新官方文档均未得到在线确认。

历史 Probes.swift.disabled 与工程外 JujiTests/JujiUITests 不在 App 中，不能恢复其测试目标。临时恢复草稿已移除。详细未验证项见根目录修改说明。
