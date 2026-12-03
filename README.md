# KeyboardShell17 0.9.10

基于用户提供的完整 KeyboardShell17 0.9.8 源码，继续编译全部原始模块；按键、候选选择、Dock、听写、输入路径保持原有实现。

## 本次变更

- 活动键盘背景：候选栏、键区和底部 Dock 共用一层原生 CABackdropLayer，只有 gaussianBlur，半径 15；无折射、饱和度或额外底色。
- 原键区图片底色、候选栏和底部填色改为透明，让背景模糊透出；模糊配置成功与否不作为撤掉原实心底色的门槛。配置失败会记录日志，并不宣称透明就是模糊成功。
- 复用原工程 KeyboardSurfaceBounds 的整体轮廓，移除亮边的上下窄带裁剪，修复左右圆角截断。白色亮边线宽由 1/scale 微增到 1.10/scale，亮度为参考值 ×1.15×1.10。暗边、阴影保持 0.9.9 的参数不动。
- 原按键绘制和按压逻辑不变；静态备忘录隐私快照仍沿用原纯色重建，不采集文档内容。这是静态快照与实时背景的明确差异。

原生私有材质可能受系统、宿主窗口和裁剪限制；运行时 configured 日志只证明参数设置完成，不证明合成器已正确采样。真机仍需确认背景采样、边缘连续性、输入、听写和前后台行为。

原始说明见 README.original-0.9.8.md。参考 GlassPlatter，第三方许可与 NOTICE 见 THIRD_PARTY/GlassPlatter/；不为未附许可证的原键盘工程擅自更换授权。作者 Ning&半生年华。

## 构建

仅手动 workflow_dispatch，macos-15-intel，原生 Xcode 分别编译 arm64/rootless 与真实 arm64e/RootHide，Apple ad-hoc 签名及 strict 校验。旧 GlassKeyboard.m 不参与编译。编译和静态验包不代表真机效果已验证。
