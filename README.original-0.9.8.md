# KeyboardShell17 0.9.8

面向已越狱的 iOS 17。拼音、候选选择、听写、系统切换和按键触摸继续由原生键盘处理。本次备忘录的崩溃报告来自 iOS 17.2.1。

- 拼音候选条使用键盘底板配色，浅色为 `#E1E2E6`。通过原生候选样式关闭展开和箭头分隔线，旧视图使用几何定位作为补充。
- 主题底板从原生候选栏开始，没有候选栏时从键区开始。备忘录的格式工具条由 App 自己显示。实时背景与备忘录快照使用同一套边界和 **30 pt** 圆角规则。
- 主键区在离屏生成主题图片，再写入现有 `UIKBKeyplaneView` 的原生图片视图。原来的字形和边框图片会在同一组原生视图中换成透明图片。正常按压反馈也更新这一组图片。
- 完整识别键区和原生图片视图后才启用替换。特殊布局、系统密码键盘以及仍需显示原生特殊键的布局按系统原样显示。键区没有额外的整块覆盖视图。
- 字符预览按原生弹泡的出现时机绘制。遇到模糊材质，预览颜色放到 `UIVisualEffectView.contentView` 内。
- 主键区等系统完成一轮绘制后一起替换图片。连续更新同一组原生图片视图时，新图接手原图的恢复记录，避免在两张主题图之间多显示一次系统图。
- 麦克风按钮可显示主题圆底。原生听写按钮进入录音动画时，主题会让出麦克风区域。WTKeyBoard 的候选栏点阵波形会保留在主题底板上方。
- 展开菜单、键盘分窗和 UIKit 抓取键区快照时，会根据原生控件的层级选择适用的绘制位置。

## 源码结构

| 文件 | 负责功能 |
| --- | --- |
| `Tweak.m` | 注册系统回调，协调键盘刷新 |
| `CandidateBar.m` | 拼音候选条、候选背景、展开按钮和竖线 |
| `Keyplane.m` | 键帽、按压反馈、布局切换、动作键 |
| `KeyplaneImages.m` | 原生键区图片的识别、替换、按压更新和恢复 |
| `KeyPreview.m` | 点按字符时的预览弹泡 |
| `Dock.m` | 地球键、听写键和听写反馈 |
| `KeyboardViews.m` | 键盘底板、绘制层和通用视图操作 |
| `Snapshots.m` | 键盘快照和多任务切换 |
| `KeyboardShell.h` | 各文件共用的类型和接口 |

## 编译

使用带 iPhoneOS SDK 的 Xcode 和对应环境的 Theos。进入解压后的 KeyboardShell17 目录。

普通 Dopamine 用标准 Theos。

    make clean THEOS_PACKAGE_SCHEME=rootless
    make package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=rootless

Dopamine RootHide 用 RootHide 版 Theos。

    make clean THEOS_PACKAGE_SCHEME=roothide
    make package FINALPACKAGE=1 THEOS_PACKAGE_SCHEME=roothide

打包结果在 packages/。软件包 ID 为 com.keyboardshell17.theme。在对应越狱环境安装 **0.9.8** 可升级旧版，安装后重新打开备忘录。

## 注入范围

过滤器按 `com.apple.UIKit` 匹配，也显式指定 `InputUI` 和 `MobileNotes`。`InputUI` 是此工程已有的系统键盘入口。启动日志会显示实际进程名，可用于区分系统键盘宿主与应用内入口。

## 真机核对

在备忘录打开格式工具条，确认格式、清单、表格和相机按钮可见并可点。再连续点按字母、切换拼音 26 键、9 键和数字页，检查字符预览及切换时的显示。用 Mac「控制台」过滤 [KeyboardShell17] 可查看加载进程及绘制状态。

- **candidate fill** 表示找到了候选栏中需要使用底板配色的视图，日志会列出该视图的类名。
- **native keyplane images** 表示已命中主键区的原生图片视图。回到系统样式的布局需要结合真机日志确认覆盖范围。
- **canvas preview** 表示已找到原生弹泡，并绘制了主题预览。
- **dictation button** 和 **canvas mic** 分别表示收到原生点击与画出完整圆底。

这些日志只含版本、视图类名、状态和尺寸。已通过 Clang 源码语义和离线几何检查。iPhoneOS SDK 构建、回调是否命中及真机画面待验证。
