# Finepin 截图核心迁移边界清单

## 盘点基线

本清单把上游截图基线的截图能力拆成可迁移的核心和需要在 Finepin 中重新组装的应用层。它只记录迁移边界，不实现截图功能，也不把上游截图基线的非截图模块带入 Finepin。

| 来源 | 版本快照 | 用途 |
| --- | --- | --- |
| `上游截图基线仓库` | `a2709ae683464dc34b6d10d135b524fac2706fb6` | 源码、资源和单元测试 |
| `上游文档仓库` | `21f2de5037cfc75739059e6096808d0d96a74446` | 产品边界、交互约束和手动验收 |
| `f/finepin` | `origin/main` `e2832937954ecbdbf3a76fad9eb1b1a72399fe80` | 当前 Finepin 包结构和应用元数据 |

上游截图基线的产品架构和交互基线见 `上游文档仓库/next/screenshot-architecture.md`。截图快捷操作的实现约束见 `上游文档仓库/done/screenshot-quick-actions/implementation.md`。共享标注手势的维护边界见 `上游文档仓库/current/screenshot-annotation-interaction.md`。

### 必须保留的产品基线

- 交互截图会话使用 `ShotDisplayCapture` 和 ScreenCaptureKit，按显示器并发取图，保留屏幕坐标与图像像素的换算。
- `QuickShotWindow` 使用 AppKit 非激活面板。第一笔拖动、焦点恢复、取消和迟到异步结果都属于产品行为。
- `QuickShotCanvas`、`ShotMarkup` 和 `Annotation*` 共同负责选区、标注、预览、历史和输出前的裁切。快捷操作和完整编辑器共享标注对象和历史规则。
- `QuickShotDelivery` 统一复制、保存、打开编辑器、识别文字和置顶截图的交接。各输出路径必须从同一个 `ShotCrop` 产生结果。
- `ShotIcons` 通过 SwiftPM 资源包加载 SVG。目录名和文件名是运行时契约。

Finepin 当前的 `Sources/RegionCaptureController.swift` 及其 `screencapture` 调用只能作为早期原型或兼容辅助，不能替代上述产品基线。尤其不能用简化的区域截图控制器代替多显示器 ScreenCaptureKit、窗口预选、标注历史、输出交接和真实焦点行为。

## Finepin 目标布局

以下是迁移完成后的建议路径。当前 Finepin 只存在根 `Sources/main.swift` 和少量基础目标，本清单不声称这些目录已经实现。

```text
Sources/
├── FinepinCore/
│   ├── Capture/       会话、屏幕和窗口取图、窗口预选
│   ├── Selection/     选区、坐标、放大镜和尺寸约束
│   ├── Annotation/    标注模型、手势、历史和离屏渲染
│   ├── Editor/        快捷操作画布和完整编辑器共用的界面层
│   ├── Export/        裁切、复制、保存、置顶和输出结果
│   ├── Platform/      屏幕、窗口服务器、权限、快捷键和本地化适配
│   └── Resources/
│       └── icon/      ShotIcons 使用的 SVG
└── main.swift         Finepin 应用组装和菜单栏入口
Tests/
└── FinepinCoreTests/  可离屏运行的核心测试
E2E/
└── ...                真实桌面截图和跨应用粘贴验收
```

`Sources/FinepinCore` 应作为 SwiftPM library target。应用入口只负责注入配置、权限、窗口呈现、快捷键和产品名称，不把 `AppDelegate+Capture.swift` 原样搬入核心库。

## 核心源码迁移表

表中的目标路径是按职责重新归档后的 Finepin 路径。文件名可保留，以下来源路径均相对于上游仓库的 `App/Sources` 目录。

| 能力 | 上游来源路径 | Finepin 目标路径 | 边界和依赖 |
| --- | --- | --- | --- |
| 截图会话 | `App/Sources/QuickShotSession.swift`<br>`QuickShotSession+Scrolling.swift`<br>`QuickShotSession+Shortcuts.swift`<br>`QuickShotSession+WindowSelection.swift`<br>`CaptureMode.swift`<br>`QuickShotSelectionMode.swift`<br>`QuickShotOutput.swift` | `Sources/FinepinCore/Capture/QuickShotSession.swift`<br>`Sources/FinepinCore/Capture/QuickShotSession+Scrolling.swift`<br>`Sources/FinepinCore/Capture/QuickShotSession+Shortcuts.swift`<br>`Sources/FinepinCore/Capture/QuickShotSession+WindowSelection.swift`<br>`Sources/FinepinCore/Capture/CaptureMode.swift`<br>`Sources/FinepinCore/Capture/QuickShotSelectionMode.swift`<br>`Sources/FinepinCore/Export/QuickShotOutput.swift` | 必须注入截图配置、原应用、焦点恢复、输出回调和权限状态。滚动截图扩展只有在 Finepin 明确保留滚动截图时迁移。 |
| 截图浮层窗口 | `QuickShotWindow.swift`<br>`QuickShotBackdrop.swift`<br>`QuickShotResizeCursor.swift`<br>`QuickShotTips.swift`<br>`QuickShotTooltip.swift` | `Sources/FinepinCore/Capture/QuickShotWindow.swift`<br>`Sources/FinepinCore/Selection/QuickShotBackdrop.swift`<br>`Sources/FinepinCore/Selection/QuickShotResizeCursor.swift`<br>`Sources/FinepinCore/Editor/QuickShotTips.swift`<br>`Sources/FinepinCore/Editor/QuickShotTooltip.swift` | 保留非激活 `NSPanel`、全空间行为、第一响应者、滚动结果替换画布和取消后的焦点恢复。 |
| 显示器取图 | `ShotDisplayCapture.swift`<br>`ScreenCaptureContent.swift`<br>`FirstScreenFrame.swift` | `Sources/FinepinCore/Capture/ShotDisplayCapture.swift`<br>`Sources/FinepinCore/Capture/ScreenCaptureContent.swift`<br>`Sources/FinepinCore/Platform/FirstScreenFrame.swift` | 依赖 ScreenCaptureKit。macOS 14 使用 `SCScreenshotManager`，macOS 13 保留首帧回退。过滤自身窗口时使用进程 ID，Finepin 不能继续硬编码上游产品名。 |
| 屏幕和窗口坐标 | `ScreenIdentity.swift`<br>`ShotSelection.swift`<br>`ShotRegionGesture.swift`<br>`ShotRegionRecord.swift`<br>`QuickShotGesture.swift`<br>`QuickShotPress.swift`<br>`QuickShotAspectLock.swift` | `Sources/FinepinCore/Platform/ScreenIdentity.swift`<br>`Sources/FinepinCore/Selection/ShotSelection.swift`<br>`Sources/FinepinCore/Selection/ShotRegionGesture.swift`<br>`Sources/FinepinCore/Selection/ShotRegionRecord.swift`<br>`Sources/FinepinCore/Selection/QuickShotGesture.swift`<br>`Sources/FinepinCore/Selection/QuickShotPress.swift`<br>`Sources/FinepinCore/Selection/QuickShotAspectLock.swift` | 保留 CG 坐标翻转、显示器可见区域、固定比例、首笔输入和拖动中 Shift 行为。不能由 `RegionCaptureController` 的单屏矩形状态替代。 |
| 窗口预选和合成 | `ShotWindowTargets.swift`<br>`ShotWindowSelection.swift`<br>`ShotWindowCaptureBatch.swift`<br>`WindowCapture.swift`<br>`WindowServer.swift`<br>`ScreenIdentity.swift` | `Sources/FinepinCore/Capture/ShotWindowTargets.swift`<br>`Sources/FinepinCore/Capture/ShotWindowSelection.swift`<br>`Sources/FinepinCore/Capture/ShotWindowCaptureBatch.swift`<br>`Sources/FinepinCore/Capture/WindowCapture.swift`<br>`Sources/FinepinCore/Platform/WindowServer.swift` | 只迁移窗口枚举、层级判断、遮挡、高亮、目标窗口匹配和合成所需的最小窗口服务器能力。不要迁移窗口管理、分屏或工作区逻辑。`ShotWindowCaptureBatch` 现有默认捕获器调用 `ScreenshotManager.captureWindow`，迁移时必须单独验证窗口截图实现，不能把 `screencapture` 当成区域截图基线。 |
| 位图和裁切 | `ShotBitmap.swift`<br>`ShotPlacedBitmap.swift`<br>`ShotCrop.swift`<br>`ShotPixelSampler.swift`<br>`ShotHighlightMask.swift` | `Sources/FinepinCore/Export/ShotBitmap.swift`<br>`Sources/FinepinCore/Export/ShotPlacedBitmap.swift`<br>`Sources/FinepinCore/Export/ShotCrop.swift`<br>`Sources/FinepinCore/Annotation/ShotPixelSampler.swift`<br>`Sources/FinepinCore/Annotation/ShotHighlightMask.swift` | 保留像素尺寸、显示尺寸、透明度、裁切、白底合成、选中高亮和马赛克取样规则。复制和保存都从同一裁切结果生成。 |
| 画布 | `QuickShotCanvas.swift`<br>`QuickShotCanvas+Controls.swift`<br>`QuickShotCanvas+Toolbar.swift`<br>`QuickShotMarkupView.swift` | `Sources/FinepinCore/Editor/QuickShotCanvas.swift`<br>`Sources/FinepinCore/Editor/QuickShotCanvas+Controls.swift`<br>`Sources/FinepinCore/Editor/QuickShotCanvas+Toolbar.swift`<br>`Sources/FinepinCore/Editor/QuickShotMarkupView.swift` | 画布同时处理选区和标注输入。控件命中必须先于底图命中，画布必须接受未激活窗口的第一次鼠标按下。依赖 `ShotMarkup`、`ShotAnnotationState`、`QuickShotControls`、`ShotCrop` 和 `ShotWindowTargets`。 |
| 标注模型和手势 | `ShotMarkup.swift`<br>`ShotMarkup+Gesture.swift`<br>`ShotMarkup+ShapeStyle.swift`<br>`ShotMarkup+StepStyle.swift`<br>`ShotAnnotationState.swift`<br>`Annotation.swift`<br>`AnnotationCircle.swift`<br>`AnnotationColor.swift`<br>`AnnotationConstraint.swift`<br>`AnnotationEdit.swift`<br>`AnnotationGesture.swift`<br>`AnnotationHistory.swift`<br>`AnnotationHitTest.swift`<br>`AnnotationInteraction.swift`<br>`AnnotationLayer.swift`<br>`AnnotationPalette.swift`<br>`AnnotationPress.swift`<br>`AnnotationPreview.swift`<br>`AnnotationSize.swift`<br>`AnnotationStyle.swift`<br>`AnnotationStyles.swift`<br>`AnnotationText.swift`<br>`AnnotationTransaction.swift`<br>`AnnotationViewport.swift`<br>`AnnotationStep.swift` | `Sources/FinepinCore/Annotation/` 下保持对应文件名 | 这是快捷操作和完整编辑器共享的核心。保留撤销重做、预览替换、命中范围、步骤编号、文字草稿、样式事务和裁切坐标。`AnnotationLayer` 及其 SwiftUI 视图仍需由 AppKit 画布承载。 |
| 标注工具和文字 | `ShapeControls.swift`<br>`ShotMosaic.swift`<br>`ShotMosaicSource.swift`<br>`ShotTextDraft.swift`<br>`ShotTextInput.swift`<br>`ShotTextLayout.swift`<br>`ShotStepLegend.swift`<br>`ShotStepNoteBubble.swift` | `Sources/FinepinCore/Annotation/` 下保持对应文件名<br>`Sources/FinepinCore/Editor/ShotTextInput.swift` | 中文输入法和候选词必须继续由 `NSTextView`、TextKit 和当前第一响应者处理。文字布局不能只依赖 SwiftUI 的显示结果。 |
| 快捷操作控件 | `QuickShotControls.swift`<br>`QuickShotToolbar.swift`<br>`QuickShotButton.swift`<br>`QuickShotDimensions.swift`<br>`QuickShotDimensionCell.swift`<br>`QuickShotDimensionField.swift`<br>`QuickShotLayout.swift`<br>`QuickShotStyleControls.swift`<br>`QuickShotStylePanel.swift`<br>`ShotEditorButtonStyle.swift` | `Sources/FinepinCore/Editor/QuickShotControls.swift`<br>`Sources/FinepinCore/Editor/QuickShotToolbar.swift`<br>`Sources/FinepinCore/Editor/QuickShotButton.swift`<br>`Sources/FinepinCore/Selection/QuickShotDimensions.swift`<br>`Sources/FinepinCore/Selection/QuickShotDimensionCell.swift`<br>`Sources/FinepinCore/Selection/QuickShotDimensionField.swift`<br>`Sources/FinepinCore/Selection/QuickShotLayout.swift`<br>`Sources/FinepinCore/Annotation/QuickShotStyleControls.swift`<br>`Sources/FinepinCore/Annotation/QuickShotStylePanel.swift`<br>`Sources/FinepinCore/Editor/ShotEditorButtonStyle.swift` | 依赖 `ShotAnnotationState`、`ShotMarkup`、全局强调色和输出动作。样式、尺寸和撤销按钮的状态必须来自共享模型，不能在 Finepin 另写一套状态。 |
| 放大镜和取色 | `QuickShotMagnifier.swift`<br>`QuickShotMagnifierTracker.swift`<br>`ShotMagnifierZoom.swift`<br>`ShotPixelSampler.swift` | `Sources/FinepinCore/Selection/QuickShotMagnifier.swift`<br>`Sources/FinepinCore/Selection/QuickShotMagnifierTracker.swift`<br>`Sources/FinepinCore/Selection/ShotMagnifierZoom.swift`<br>`Sources/FinepinCore/Annotation/ShotPixelSampler.swift` | 依赖显示器底图、当前指针、屏幕边界和取样像素。需要保留屏幕边缘和多显示器验收。 |
| 输出交付 | `QuickShotDelivery.swift`<br>`ShotAfterCapture.swift`<br>`ShotSavePanel.swift`<br>`ScreenshotManager.swift`<br>`QuickShotOutput.swift`<br>相关调用见 `AppDelegate+Capture.swift` | `Sources/FinepinCore/Export/QuickShotDelivery.swift`<br>`Sources/FinepinCore/Export/ShotAfterCapture.swift`<br>`Sources/FinepinCore/Export/ShotSavePanel.swift`<br>`Sources/FinepinCore/Export/ScreenshotManager.swift` | 复制使用 `NSPasteboard`，保存使用 `NSSavePanel` 和 PNG，编辑器交接传递裁切图、历史、选中高亮和文字草稿。`ScreenshotManager` 的文件名和 PNG 辅助函数可以迁移，`screencapture` 取图调用不能成为 QuickShot 的替代实现。 |
| 完整编辑器 | `ShotEditorView.swift`<br>`ShotEditorDragInput.swift`<br>`ShotEditorOutputButton.swift`<br>`ShotPage.swift`<br>`ShotKeyCommand.swift`<br>`WindowPresenter+ShotEditor.swift` | `Sources/FinepinCore/Editor/ShotEditorView.swift`<br>`Sources/FinepinCore/Editor/ShotEditorDragInput.swift`<br>`Sources/FinepinCore/Editor/ShotEditorOutputButton.swift`<br>`Sources/FinepinCore/Editor/ShotPage.swift`<br>`Sources/FinepinCore/Platform/ShotKeyCommand.swift`<br>`Sources/main.swift` 中注入窗口呈现 | `WindowPresenter+ShotEditor.swift` 只迁移编辑器所需的窗口呈现逻辑。保留快捷操作和编辑器之间的历史、文字草稿和输出一致性。 |
| 置顶截图 | `PinnedShot.swift`<br>`PinnedShotControls.swift`<br>`PinnedShotDocument.swift`<br>`PinnedShotGeometry.swift`<br>`PinnedShotHoverView.swift`<br>`PinnedShotManager.swift`<br>`PinnedShotPanel.swift`<br>`PinnedShotSource.swift`<br>`PinnedShotStream.swift`<br>`PinnedShotSurface.swift`<br>`PinnedShotZoom.swift` | `Sources/FinepinCore/Export/PinnedShot/` | 这是截图场景的可选扩展，不是迁移 QuickShot 核心的前置条件。若 Finepin 保留置顶截图，必须连同 `QuickShotDelivery` 的 pin 回调和对应测试一起迁移。 |

## 资源和本地化

### SVG 资源

`ShotIcons.load` 使用 `Bundle.module`，从 `icon` 子目录按名称加载模板图片。以下资源需要一起迁移到 `Sources/FinepinCore/Resources/icon/`，不能改成散落在应用 bundle 根目录。

```text
Arrow.svg
AspectRatioLock.svg
AspectRatioUnlock.svg
Circle.svg
Close.svg
Copy.svg
Download.svg
Highlighter.svg
Line.svg
Mosaic.svg
Number.svg
OpenInEditor.svg
Pen.svg
Pin.svg
RecognizeText.svg
Rectangle.svg
Redo.svg
RegionHighlight.svg
SaveToFolder.svg
ScrollingCapture.svg
Text.svg
Undo.svg
```

来源目录是 `上游截图基线仓库/App/Sources/Resources/icon/`。Finepin 的 SwiftPM target 需要声明 `.copy("Resources/icon")`，并在构建后的 bundle 中验证 `Contents/Resources/icon/*.svg`。

### 字符串和应用元数据

截图核心至少需要以下来源文件中的截图相关键，迁移时应从完整词典中筛选实际引用，不能把窗口管理、语音或工作区文案整包复制。

- `App/Sources/Resources/en.lproj/Localizable.strings`
- `App/Sources/Resources/en.lproj/Localizable.stringsdict`
- `App/Sources/Resources/zh-Hans.lproj/Localizable.strings`
- `App/Sources/Resources/zh-Hans.lproj/Localizable.stringsdict`
- `App/Sources/Strings+Capture.swift`
- `App/Sources/Strings+Annotation.swift`
- `App/Sources/Strings+Editor.swift`
- `App/Sources/Strings+Common.swift`
- `App/Sources/Strings+HUD.swift`
- `App/Sources/Strings+NumberInput.swift`
- `App/Sources/Strings+Pin.swift`，仅在保留置顶截图时需要

建议目标是 `Sources/FinepinCore/Resources/en.lproj/` 和 `Sources/FinepinCore/Resources/zh-Hans.lproj/`，键声明放在 `Sources/FinepinCore/Platform/Strings+*.swift`。`InfoPlist.strings` 只迁移 Finepin 实际需要的权限说明，不迁移麦克风和语音识别文案。

## 依赖关系

```text
QuickShotSession
  ├─ ShotDisplayCapture ─ ScreenCaptureKit + ScreenIdentity + ShotBitmap
  ├─ QuickShotWindow ─ QuickShotCanvas ─ QuickShotMarkupView
  │                    ├─ QuickShotControls
  │                    ├─ ShotMarkup + Annotation*
  │                    └─ ShotCrop + ShotWindowTargets
  ├─ ShotWindowSelection + ShotWindowCaptureBatch
  └─ QuickShotDelivery
       ├─ ShotCrop
       ├─ ScreenshotManager
       ├─ ShotSavePanel
       ├─ ShotEditorView handoff
       └─ optional PinnedShot / TextExtractor adapters
```

以下依赖不应通过复制 上游截图基线 应用类型解决，而应在 Finepin 的应用组装层提供适配。

| 上游截图基线 依赖 | 使用位置 | Finepin 处理 |
| --- | --- | --- |
| `AppModel`、`Config`、`ConfigStore` | 会话配置、标注默认样式、强调色、保存目录和截图后动作 | 抽取截图所需的最小配置到 `Sources/FinepinCore/Platform/`，由 `main.swift` 或应用层注入 |
| `HUD` | 权限失败、滚动失败、输出状态和文字识别提示 | 通过输出或提示回调注入，核心库不依赖 上游截图基线的 HUD 单例 |
| `AppDelegate+Capture.swift` | 组装会话、暂停快捷键、隐藏自有窗口、恢复焦点 | 不原样迁移。把组装放到 Finepin 应用入口，核心只接受回调和依赖 |
| `WindowServer`、`ScreenIdentity` | 屏幕坐标、窗口列表、遮挡和窗口关闭检测 | 只保留截图所需的 Platform 适配。窗口移动、分屏和工作区逻辑排除 |
| `WindowPresenter` | 打开编辑器和窗口焦点 | 只迁移编辑器呈现适配，不能把上游截图基线的设置窗口和命令面板带入 |
| `TextExtractor` | OCR 输出 | 作为可选的截图后动作适配。OCR 不应成为画布核心依赖 |
| `PinnedShot*` | 置顶截图输出 | 仅在产品范围确认后迁移整组，不能只复制 pin 按钮 |
| `Localization` | SVG 模板图和文案语言 | 迁移 Finepin 的本地化入口，避免引用 上游截图基线的全局单例 |

## 测试迁移表

测试目标路径按 Finepin 的 SwiftPM test target 规划为 `Tests/FinepinCoreTests/`。测试文件名可以保留，测试夹具和替代输入需要随核心一起迁移。

| 范围 | 上游截图基线 测试来源 | Finepin 目标和说明 |
| --- | --- | --- |
| 显示器取图和输出像素 | `App/Tests/ShotDisplayCaptureTests.swift`<br>`App/Tests/WindowCaptureTests.swift`<br>`App/Tests/WindowSnapshotTests.swift` | `Tests/FinepinCoreTests/Capture/`。ScreenCaptureKit 的真实调用仍需桌面验收，离屏测试只验证配置、排序、坐标和错误分支。 |
| 窗口预选和窗口合成 | `ShotWindowSelectionTests.swift`<br>`ShotWindowTargetsTests.swift`<br>`ShotWindowCaptureBatchTests.swift` | `Tests/FinepinCoreTests/Capture/`。覆盖前后层级、不可选窗口、遮挡、关闭窗口和取消迟到回调。 |
| 会话选区和输入 | `QuickShotRegionTests.swift`<br>`QuickShotWindowSnapTests.swift`<br>`QuickShotPressTests.swift`<br>`QuickShotFixedTests.swift`<br>`QuickShotLayoutTests.swift`<br>`QuickShotDimensionsTests.swift`<br>`QuickShotMagnifierTests.swift`<br>`QuickShotTextInputTests.swift`<br>`ShotRegionGestureTests.swift`<br>`ShotRegionRecordTests.swift`<br>`ShotSelectionTests.swift` | `Tests/FinepinCoreTests/Selection/`。覆盖第一笔拖动、固定比例、屏幕边界、放大镜、取色、中文输入和窗口吸附。 |
| 位图和裁切 | `ShotBitmapTests.swift`<br>`ShotPlacedBitmapTests.swift`<br>`ShotCropTests.swift`<br>`ScreenshotTests.swift` | `Tests/FinepinCoreTests/Export/`。覆盖像素尺寸、透明度、裁切、白底合成和 PNG 结果。 |
| 标注模型和历史 | `ShotAnnotationStateTests.swift`<br>`ShotAnnotationLayerTests.swift`<br>`ShotKeyCommandTests.swift`<br>`ShotShapeInputTests.swift`<br>`ShotMosaicTests.swift`<br>`ShotMosaicStyleTests.swift`<br>`ShotStepInputTests.swift`<br>`ShotStepLegendTests.swift`<br>`ShotStepNumberTests.swift`<br>`ShotTextAnnotationTests.swift`<br>`ShotTextPlacementTests.swift` | `Tests/FinepinCoreTests/Annotation/`。覆盖工具状态、命中、步骤编号、文字布局、马赛克取样、撤销重做和快捷键。 |
| 画布和编辑器拖动 | `ShotEditorDragInputTests.swift`<br>`ShotEditorView.swift` 的相关测试夹具<br>`QuickShotLayoutTests.swift`<br>`QuickShotPressTests.swift` | `Tests/FinepinCoreTests/Editor/`。当前没有覆盖所有 AppKit 首击和焦点行为的离屏测试，真实桌面用例必须补齐。 |
| 输出交接 | `ShotAfterCaptureTests.swift`<br>`PinnedShotDeliveryTests.swift`<br>`ScreenshotTests.swift` | `Tests/FinepinCoreTests/Export/`。`QuickShotDelivery` 当前没有同名直接测试，Finepin 需要新增覆盖复制、保存、打开编辑器、取消保存面板、失败回调和 pin 回调的测试。 |
| 图标资源 | `QuickShotIconTests.swift`<br>`StepToolIconTests.swift` | `Tests/FinepinCoreTests/Editor/`。除模板颜色和工具映射外，构建检查还要确认 SVG 已进入 bundle。 |
| 滚动截图 | `ScrollShot*Tests.swift`、`ScrollShotIntegrationTests.swift` | 只有 Finepin 明确保留滚动截图时迁移到 `Tests/FinepinCoreTests/Scrolling/`。它不应阻塞首个区域、窗口和全屏截图核心。 |
| 置顶截图 | `PinnedShot*Tests.swift` | 只有 Finepin 明确保留置顶截图时迁移到 `Tests/FinepinCoreTests/PinnedShot/`。 |

`QuickShotDelivery`、`QuickShotControls` 和 `QuickShotWindow` 的一部分行为目前由组合测试和桌面验收覆盖，不能因为没有同名测试文件就省略验证。

## 不迁移的非截图模块

下列模块不进入 `FinepinCore`，也不能通过复制 `AppDelegate`、`AppModel` 或 `Router` 的方式间接带入。

- 分屏和窗口管理，包括 `Zone*`、`WindowManager` 的窗口移动、`WindowAccess` 的 AX 移动调用、`DragSnap*`、工作区和窗口启动器。
- 保持唤醒和盖上屏幕策略，包括 `Awake*`、`LidSleep*`。
- 指针增强和抖动检测，包括 `Mouse*`、`ShakeDetector`、指针高亮和鼠标移动增强。
- 屏幕标尺和测量工具，包括 `Ruler*`、边缘检测和测量输出。
- 语音控制和语音识别入口，包括 `VoiceManager`、语音权限和语音到 Agent 的路由。
- Rectangle 导入和 Rectangle URL 接管，包括 `RectangleImport.swift` 和 `RectangleURLs.swift`。
- 通用 Agent、MCP、HTTP 服务、命令面板和远程控制。截图核心可以保留明确的本地输出回调，不能依赖 上游截图基线的通用 API。
- 上游截图基线的设置页、状态菜单、登录项、更新器、通用权限文案和工具箱功能。Finepin 如需更新或菜单栏能力，应在应用层重新定义，不从截图核心隐式带入。

窗口枚举、窗口层级和 Screen Recording 权限是截图的基础设施。它们属于截图核心的最小依赖，不等于迁移窗口管理模块。

## Bundle、产品名和权限适配

上游截图基线的构建脚本和 `上游应用.app/Contents/Info.plist` 使用以下值。迁移到 Finepin 时必须显式替换，不能让旧字符串通过复制源码进入产品。

| 上游值 | Finepin 当前值 | 适配要求 |
| --- | --- | --- |
| 上游 SwiftPM package | `Finepin` | 核心 target 使用 `FinepinCore`，应用 target 名称按 Finepin 构建脚本确定 |
| 上游 executable | `Finepin` | `Info.plist`、构建脚本、启动路径和 E2E 进程名统一 |
| 上游应用 bundle | `.build/Finepin.app` | 验收和脚本使用 Finepin bundle |
| 上游 Bundle ID | `dev.finepin.app` | 代码签名、Screen Recording 授权和 E2E 启动配置使用 Finepin ID |
| `CFBundleName` 上游值 | `Finepin` | 本地化 app 名称、窗口标题和错误文案一起替换 |
| `Bundle.module` 的 `icon` 子目录 | 同名目标资源目录 | 目录名、SVG 文件名和 SwiftPM `.copy("Resources/icon")` 保持一致 |
| `AppIcon.icns` | Finepin 自有图标 | 不把上游截图基线的应用图标当作核心资源迁移 |
| Screen Recording 权限 | Finepin 签名身份 | 真实验收按 Finepin 的签名重新授权。权限不能由单元测试代替 |
| 自身窗口过滤适配 | 以进程 ID 过滤自身窗口的 Finepin 适配 | 方法名、文案和错误提示不能继续写上游产品名。过滤语义必须保留 |

截图核心不应读取上游截图基线的配置路径、URL scheme、更新服务器或 Agent 环境变量。保存目录、快捷键、截图后动作、默认标注样式和权限状态应由 Finepin 应用层注入。

## 许可证边界

上游截图基线根目录的 `LICENSE` 是 MIT License，版权声明为 `Copyright (c) 2026 ostapondo`。迁移任何上游截图基线 Swift 源码、SVG、测试夹具或其他实质性代码时，Finepin 必须随交付保留这份 MIT 许可证和版权声明，并在 Finepin 发布包或源码根目录提供可追溯的 NOTICE 记录。

本清单本身只记录来源和迁移规划，不授予额外许可证，也不改变 Finepin 自有代码的版权归属。Finepin 当前仓库没有已跟踪的 `LICENSE` 文件，开始复制源码前要先决定许可证文件和第三方归属的落点。没有完成这一步时，不应把迁移后的代码标记为可发布。

上游截图基线的资源和测试如果被拆分、改名或组合，仍要保留来源记录。Finepin 自己新增的应用组装、产品文案、签名配置、E2E 驱动和私有功能不应被写入上游截图基线的版权范围。

## 可追溯借鉴审查

迁移时不能只把代码复制到 Finepin 后再用一个总括说明替代来源记录。每个提交应在变更说明或审查表中保留来源文件、目标文件、处理分类、许可证归属和品牌扫描结果。下面的分类是首轮迁移的最低记录集。

| 来源文件或来源范围 | Finepin 目标文件或范围 | 处理分类 | 许可证和归属 | 审查要求 |
| --- | --- | --- | --- | --- |
| `App/Sources/QuickShotSession*.swift`、`CaptureMode.swift`、`QuickShotSelectionMode.swift` | `Sources/FinepinCore/Capture/` | 复用后改写 | 保留 MIT 许可证和 `Copyright (c) 2026 ostapondo` 归属 | 记录每个改写文件，移除应用组装和品牌专用依赖 |
| `ShotDisplayCapture.swift`、`ScreenCaptureContent.swift`、`FirstScreenFrame.swift` | `Sources/FinepinCore/Capture/` 和 `Sources/FinepinCore/Platform/` | 复用后改写 | 保留 MIT 许可证和来源记录 | 保留 ScreenCaptureKit 取图、权限和自身窗口过滤语义，改写进程和产品适配 |
| `QuickShotWindow.swift`、`QuickShotCanvas*.swift`、`ShotMarkup*.swift`、`Annotation*.swift` | `Sources/FinepinCore/Selection/`、`Annotation/`、`Editor/` | 复用后改写 | 保留 MIT 许可证和来源记录 | 记录 AppKit、SwiftUI、输入法和窗口焦点改写，不把设置页或通用菜单带入 |
| `QuickShotDelivery.swift`、`ShotCrop.swift`、`ScreenshotManager.swift`、`ShotSavePanel.swift` | `Sources/FinepinCore/Export/` | 复用后改写 | 保留 MIT 许可证和来源记录 | 区分 PNG、剪贴板、编辑器交接和可选输出。辅助命令行取图不能冒充产品基线 |
| `Resources/icon/*.svg`、截图相关本地化键和声明文件 | `Sources/FinepinCore/Resources/`、`Platform/Strings+*.swift` | 复用资源并改写文案 | 资源随代码保留 MIT 归属，Finepin 新增文案归 Finepin | 逐项核对资源文件名、Bundle 路径、翻译键和用户可见品牌 |
| 上游测试目录中的对应截图测试文件 | `Tests/FinepinCoreTests/` | 复用测试意图并改写夹具 | 测试代码保留 MIT 归属，Finepin 新增测试独立记录 | 记录哪些测试直接迁移、哪些重写为 Finepin 适配、哪些需要新增真实桌面用例 |
| `AppDelegate+Capture.swift`、`WindowPresenter+ShotEditor.swift` 和产品构建脚本 | `Sources/main.swift`、Finepin 构建和应用适配文件 | 改写，不直接复制 | 只保留必要的上游来源说明，Finepin 新组装代码归 Finepin | 只抽取截图所需依赖。不要带入通用设置、Agent、更新器或其他非截图模块 |
| Finepin 现有应用入口、`Package.swift`、`Info.plist`、CI 和 E2E 驱动 | Finepin 对应现有文件 | 新写或独立维护 | 归 Finepin，不声明为上游代码 | Bundle ID、可执行文件、签名、权限、测试进程和发行路径都以 Finepin 为准 |

### 归属和品牌清理规则

- 复用或改写的 Swift、SVG、测试和夹具都要能回溯到上表中的来源范围，并随源码分发 MIT 许可证和版权声明。
- 新写的 Finepin 应用组装、产品文案、构建脚本、签名配置、CI、E2E 驱动和私有功能不应被表述为上游代码，也不应被隐藏成“自动迁移”的结果。
- 用户可见文案、Bundle 元数据、错误信息、脚本输出、CI 日志、测试报告和发行包内容都要使用 Finepin 品牌或中性来源描述。上游产品名只允许出现在外部合规记录需要的受限审查输入中，不进入 Finepin 仓库和产物。
- 每次迁移提交都要记录源码扫描和构建产物扫描结果。扫描没有通过时，不得标记为可发布。

## 验证命令和验收边界

本清单 PR 只修改文档，不执行应用构建、单元测试或桌面截图。迁移实现后至少执行以下检查，并在 PR 或交接记录中区分命令结果和真实桌面结果。

### 来源和文档检查

```sh
cd /path/to/upstream-screenshot-baseline
(cd App && swift build)
./scripts/test.sh
./scripts/lint.sh

UPSTREAM_DOCS=/path/to/upstream-docs
(cd "$UPSTREAM_DOCS" && pnpm lint)

git diff --check
```

### 来源和发行产物扫描

在本地或 CI 中通过环境变量提供禁止出现的上游品牌字符串，避免把该字符串写入 Finepin 仓库。

```sh
: "${FORBIDDEN_BRAND:?set the upstream brand string for this audit}"
rg -n -i "$FORBIDDEN_BRAND" . --glob '!.git/**'
find .build/Finepin.app -type f -print0 | xargs -0 strings | rg -n -i "$FORBIDDEN_BRAND"
```

两条扫描都应返回零命中。需要保留法律归属时，只保留 MIT 许可证和版权声明，不把上游产品名写入用户文案。

### Finepin 核心检查

```sh
cd /Users/noisefan/code/oss/p/f/finepin
swift package dump-package
swift test --disable-sandbox --scratch-path .build/test
./scripts/build.sh
./scripts/check.sh
```

构建后检查资源和产品名，示例命令如下。

```sh
app=.build/Finepin.app
plutil -extract CFBundleIdentifier raw -expect string "$app/Contents/Info.plist"
plutil -extract CFBundleExecutable raw -expect string "$app/Contents/Info.plist"
find "$app/Contents/Resources/icon" -type f -name '*.svg' | sort
codesign --verify --strict -R='identifier "dev.finepin.app"' "$app"
```

### 真实桌面验收

单元测试不能代替以下路径。按照 `上游文档仓库/next/screenshot-architecture.md` 的 T01 至 T18 记录构建版本、macOS 版本、芯片、显示器缩放、签名应用路径、权限、输入法和输出证据。

- 从其他应用触发区域、窗口和全屏截图，确认第一笔拖动有效，屏幕遮挡和指定窗口内容符合预期。
- 在快捷操作和完整编辑器分别创建、移动、删除、撤销和重做矩形、箭头、马赛克、步骤编号和文字。
- 使用简体拼音输入法确认候选词不会结束截图，确认复制和保存的文字布局一致。
- 取消截图、切换应用、取消保存面板并等待旧的异步取图回调返回，确认焦点、会话和新一轮截图不受影响。
- 在多显示器、屏幕边缘、全屏应用和窗口部分出屏场景检查放大镜、取色、工具栏位置和最终像素。
- 对复制结果在其他应用粘贴，对保存结果解码 PNG，核对像素宽高、标注、透明度和裁切边界。

任何只运行 `RegionCaptureController` 或只调用 `/usr/sbin/screencapture` 的验证，都只能说明原型辅助路径可用，不能作为 Finepin 截图核心迁移通过的证据。
