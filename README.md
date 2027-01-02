# 橘记 Juji

原生 SwiftUI iOS 26 随手记，LiveContainer 使用；0.5.1 build 14 交接候选，未发布。Bundle ID：com.killerorange.juji。

笔记、日记、私密和书影都保存在本机。书影支持完整手填、相册封面、墙/列表、月年统计、分享卡及 Markdown 导出。远程资料仅在显式搜索/选取时请求；八个候选适配器均未在线验证，默认关闭，豆瓣仅网站入口/手填。九源探测失败事实见 Verification/catalog-probes.json。

新版写备份 v3、读 v1/v2/v3。读旧备份保留本机书影；私密密钥不入备份，换机可能无法解密。安装前容器外保存备份，保持原签名和 Bundle ID，勿卸载或清数据。

自动测试已关闭，用户实测为准。工程仅 App 目标，历史测试源码未引用。Codemagic 只构建未签名 IPA；GitHub workflow 已停用。Windows 静态检查通过不代表 Swift 编译或装机通过。

本轮改动、根因实证/推测、逐源失败、许可证与未验证项详见《修改说明-0.5.1.md》。发行准备见 RELEASE-PREPARATION.md。
