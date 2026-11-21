# 久伴 Everly

Everly 是面向成年用户的 iOS AI 陪伴应用。五个主入口为聊天、关系、动态、珍藏和我的角色。角色、会话、媒体和设置保存在本机。对话、图片和语音调用用户在 App 中配置的服务。

## 安装模拟器测试包

本轮在 Xcode 27.2 和 iOS 27.2 模拟器验证。测试包路径见 [验收记录](docs/ACCEPTANCE.md)。解压后启动目标模拟器，再从终端执行以下命令。多个模拟器同时运行时，将 `booted` 换成 `xcrun simctl list devices booted` 输出的目标 UDID。

```sh
xcrun simctl install booted /path/to/Everly.app
xcrun simctl launch booted com.everlyai.everly
```

首次启动需在本机选择出生日期并确认成年声明。随后从「我的角色」新建或导入角色。

iOS 27.2 模拟器的实时通话采集已在 iPhone Duo 的 24B91016s 运行时验证。常规 24B8117 运行时会显示音频设备不可用。

## 配置模型服务

打开侧栏「我的」→「模型服务」。分别选择「对话」「视觉理解」「图片生成」「语音转文字」和「文字转语音」，填写兼容端点的 Base URL 和模型名，输入服务要求的 API Key，启用后保存。视觉可跟随对话配置。根据供应商的实际路径填写 Base URL，例如以 `/v1` 结尾。公网端点使用 HTTPS，受控局域网服务可使用 HTTP。服务允许免鉴权时，API Key 可以留空。

连接检测请求模型列表。供应商缺少列表接口时可保存手动输入的模型名。保存后在聊天里发一条非敏感测试消息，逐项测试视觉、出图及语音。服务调用会把完成请求所需的对话、附件摘录和已启用的生活摘要发送给对应供应商。密钥随配置保存在本机，不随备份导出。

## 从源码运行

用 Xcode 打开 `Everly.xcodeproj`，选择 Everly scheme 和 iOS 模拟器。命令行也可运行：

```sh
xcodebuild -scheme Everly -configuration Debug \
  -destination 'platform=iOS Simulator,name=iPhone 17' build
xcodebuild -scheme Everly \
  -destination 'platform=iOS Simulator,name=iPhone 17' \
  -parallel-testing-enabled NO -only-testing:EverlyTests test
```

本版文档范围为 TXT、Markdown、JSON、日志／代码、CSV 和 PDF，附扫描 OCR。详见 [文件支持矩阵](docs/DOCUMENT_SUPPORT.md)。

[需求](docs/REQUIREMENTS.md) · [实施进度](docs/TODO.md) · [维护指南](MAINTENANCE_GUIDE.md) · [验收记录](docs/ACCEPTANCE.md)
