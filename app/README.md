# 力量训练与测评 iOS 应用（阶段 1）

按 [设计文档 v1.7](../docs/) 实现的首个版本。PRD 的 16 项 P0 功能都有对应代码，其中贴纸模式的几个子项没做，见文末。

这里是 iOS 版。安卓版见[安卓版补充设计](../docs/10-安卓版补充设计.md)，代码在 [`android/`](./android/README.md)，已写到第 1 包（外壳、能力探测、崩溃记录），还没有编译和上机。阶段 1 改为先在安卓手机上验证。

> **当前状态：代码写完，还没有在 Xcode 里编译过，也没有上过真机。**
> 开发环境没有 Mac。算法内核已在 Linux 上编译并通过测试；应用层只做了替代检查（见“验证情况”）。第一次用 Xcode 编译时，可能需要改几处接口写法。

## 目录

| 位置 | 内容 |
| --- | --- |
| `SportKernel/` | 算法内核，只依赖 Foundation。另含贴纸识别（AprilTag 3.4.5，BSD-2 许可） |
| `SportApp/` | iOS 应用与 Xcode 工程 |
| `../.github/workflows/ios-build.yml` | 在 GitHub 的苹果电脑上自动编译和测试 |

## 编译

**有 Mac：** 需要 Xcode 16 或更新版本。

1. 打开 `SportApp/SportApp.xcodeproj`。
2. 在 Signing & Capabilities 里选自己的 Team，把 Bundle Identifier 从 `com.example.sportapp` 改成自己的。
3. 接上 iPhone（iOS 17 以上），运行。工程默认用 Release 方式运行，因为 Debug 方式下逐帧追踪可能跟不上 60 fps。

**没有 Mac：** 把整个 `sport` 文件夹推到 GitHub 仓库，Actions 里的 “iOS build” 会自动编译并跑测试。这一步只能确认能否编译。装到手机仍然需要 Mac，或者配置签名后走 TestFlight。

只跑内核测试：在 `SportKernel/` 下执行 `swift test`，Mac、Linux 和 Windows 版 Swift 理论上都可以，目前只在 Linux 上跑过。

## 功能对应

| 功能 | 主要代码 |
| --- | --- |
| F1.1 杠铃追踪、F1.14 预检与标定 | `Capture/RecordingPipeline`、`CameraController`；内核 `PlateLocator`、`PlateTracker`、`Calibration` |
| F1.4a 单次指标 | 内核 `SetEngine`、`Settlement`、`Segmenter` |
| F1.5 负荷速度曲线 | 内核 `LoadVelocityProfile`；`Insights/ProfileCurveScreen` |
| F1.7a 语音播报 | `Audio/Announcer`、`VoiceClips` |
| F1.8a 回放叠层、F1.13 纠错 | `Train/ReviewScreen`、`ReviewModel`；内核 `TraceAnalyzer`、`RepEditing` |
| F1.10a 训练记录 | `Train/TrainHome`、`RecordFlow` |
| F1.12a 动作库 | `Train/ExerciseViews`；内核 `ExerciseCatalog` |
| F2.2、F2.3a、F2.4a、F2.7a 跳跃 | `Lab/`、`Capture/PlainRecorder`；内核 `Jump` |
| F5.1a 历史与纪录 | `Insights/InsightsHome`；内核 `Records` |
| F5.3a 导入、空间、CSV | `Import/`、`Capture/VideoTrimmer`、`Storage/Exporter`、`Profile/ProfileHome` |
| F5.5 身体参数 | `Profile/ProfileHome` |

## 验证情况

| 部分 | 做过的检查 | 没做的 |
| --- | --- | --- |
| 算法内核 | 62 项测试通过。故意改错 21 处规则，测试全部能发现。跨分支用例与 `docs/06-设计规则复算.mjs` 的结果一致到小数点后三位 | 真实录像 |
| 应用逻辑 | 用手写的苹果接口替身编译，并在 Linux 上实际运行录制管线、存储、复核、跳跃和导出，103 项检查通过。画面是合成的 | Xcode 编译；真实数据库、相机、语音和视频读写 |
| 界面 | 只做了类型检查 | 没有看过任何一个页面的实际样子 |

替身是按公开文档手写的，写错的地方检查不出来。合成画面比真实环境干净得多，这里的误差数字不能当作精度结论。

### 首次真机要先看的几件事

“我的 → 原型实测”会直接显示前三项的结果。

1. 播报：激活音频是否在 35 ms 内，安静和放音乐时各测一轮。实际起音要用另一台设备录音测。
2. 追踪：出帧到追踪完成的 P95 是否在 37 ms 内，相机丢了多少帧。
3. 静置噪声：是否低于 1 mm。超过就不出 MPV。
4. 起止口径差：本应用的 MCV 比“速度从零到零”的设备高多少。
5. 240 fps 录制是否稳定，导入慢动作原片后是否识别为 240 fps。
6. 裁剪后的视频与轨迹是否仍然对齐。

## 实现时对设计的补充

写代码时发现设计没有写明或行不通的地方，按下面的方式处理。确认后应补回设计文档。

| 问题 | 处理 |
| --- | --- |
| 59.94 fps 下丢一帧，加上重捕需要两帧，缺口是 50.05 ms，刚好超过 50 ms 上限 | 缺口先折算成整数帧再比较 |
| 5 帧尾部之后，网格点可能还要再等一帧源画面，60 fps 下最坏约 117 ms，不是 100 ms | 按实际等待。33 ms 的延迟余量因此少了约 17 ms |
| 实时平滑有约 40 ms 滞后，粗终点会偏晚 | 确认后用原始样本重新定位，再开始数尾部 |
| 硬拉前的预紧、深蹲底部的微动会被当成动作开始 | 上升不到 5 cm 不算进入向心 |
| 没有录好的语音素材 | 首次启动用系统中文语音合成并缓存，之后只读缓存 |
| Vision 追踪器的框中心误差会直接变成速度误差 | 只在跟丢后用它提示大致位置，位置一律来自片面外圆 |
| 直通裁剪只能从关键帧开始 | 一律按帧重新编码，核对帧数和时间后才替换原片 |
| 跳跃素材缺少时间信息时，规则没写怎么处理 | 按“无法核实”处理，不出正式成绩 |
| 两个本地库各含一部分数据模型，提前挂迁移计划可能打不开旧库 | 首版不挂，增加第二版模型时再接入，先在副本上验证 |

### 这一版没有做的

- 贴纸模式的 2 倍镜头、4K 局部读取和全行程距离检查。贴纸结果因此一律标为工程对照，不进曲线和纪录。
- 大视频不参与系统备份的标记。
- P1、P2 的全部功能，包括 iCloud 同步、引体、力速剖面和 PDF。
