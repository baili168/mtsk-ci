# 红笺墨语

红笺墨语是一款支持 iOS 16 及以上版本的阅读器，支持本地 EPUB 和 TXT 导入、在线书源、漫画和听书。

- [GitHub 源码仓库（cloudmantou/mtsk-open-source）](https://github.com/cloudmantou/mtsk-open-source)
- [App Store（美区）](https://apps.apple.com/us/app/%E7%BA%A2%E7%AC%BA%E5%A2%A8%E8%AF%AD/id6768168121)
- [开发者 X（@cloud8813942671）](https://x.com/cloud8813942671)
- [开发者 B 站主页](https://space.bilibili.com/275649236?spm_id_from=333.1007.0.0)
- [点击加入红笺墨语开发交流群（QQ）](https://qm.qq.com/q/izSWsOvSv0)

## 本地构建

用 Xcode 打开 `mtsk.xcodeproj`，选择 `mtsk` scheme 和 iOS 模拟器，解析 Swift Package 依赖后运行。公开源码可直接构建。官方模型功能需要维护者本机提供服务配置，省略该配置时官方模型入口会提示服务不可用。

也可以使用 GitHub Actions 自动构建未签名 IPA：推送到 `main` 后自动打包，也支持手动运行。操作步骤和构建失败排查见 [GitHub Actions 构建说明](docs/GITHUB_ACTIONS_BUILD.md)。

iOS 回归必须覆盖 **iOS 16.2**，新版模拟器只作补充。CI 自动准备 iPhone 14；本地请先在 Xcode 安装 iOS 16.2 运行时并创建 iPhone 14，再执行 `bash tools/run_simulator_tests.sh tests`。缺少指定运行时或设备时测试会停止，不会改用其他版本。

贡献代码请提交 Pull Request，由维护者在本地审计后合并。维护者流程见[仓库维护说明](docs/REPOSITORY_MAINTENANCE.md)。

## 开源许可

项目自有代码采用 [GPL-3.0-only](LICENSE)。你可以修改和再分发，分发衍生版本时须按同一许可证提供对应源代码。

再分发时须保留[署名声明](NOTICE.md)，包括原项目 GitHub 仓库地址及开发者 X 主页。第三方组件继续适用各自的许可证，请一并保留相应声明。
