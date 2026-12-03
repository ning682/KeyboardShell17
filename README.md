# KeyboardShell17 0.9.9

基于提供的 KeyboardShell17 0.9.8 **完整源码**。原有键帽、候选栏、Dock、输入、快照和键盘底板逻辑均按原源码保留；本次仅在原刷新链路末尾附加同一块键盘轮廓的亮边、暗边、阴影。三项亮度/透明度相对参考值均乘 `1.15`；阴影半径 `2.8 pt`、偏移 `8.03 pt` 不变。不新增玻璃底板或改动按键绘制。

轮廓边界由原工程 `KeyboardSurfaceBounds` 计算，覆盖能够识别的候选栏、键区与底部 Dock。新视图完全透明、不接受触摸，绘制三种效果。原工程 8 个 `.m` 模块完整编译，附加 `RimEffects.m`；旧的单文件 `GlassKeyboard.m` 保留作历史参考但**不参与编译**。原始说明见 `README.original-0.9.8.md`。

参考 GlassPlatter（`ning682/GlassPlatter`）边缘强度配置；其许可/NOTICE 保留于 `THIRD_PARTY/GlassPlatter/`。原始键盘工程未附项目级许可证，不将其声称为 Apache-2.0。Maintainer/Author 为 Ning&半生年华。

## 构建与验证

`.github/workflows/build.yml` 仅接受手动 `workflow_dispatch`，分别以 Xcode 编译 arm64 rootless 与 arm64e RootHide 并签名打包；版本 0.9.9。构建前需确认仓库 main 与待构建源码一致。语法检查及构建成功不等于设备上效果已经验证。真机需要检查插件加载日志、候选栏与 Dock 是否在同一轮廓、按键/听写/密码键盘/快照有无回归；不得仅凭包内架构宣称实际效果。
