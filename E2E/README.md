# Finepin E2E

这是 Finepin 的原生 macOS E2E 骨架。用例定义在 `plans.json`，runner 由 `FinepinE2E.swift` 提供，入口是 `scripts/e2e.sh`。

```sh
scripts/e2e.sh --list
scripts/e2e.sh --case app.launch.identity
scripts/e2e.sh --all
scripts/e2e.sh --build-root /tmp/finepin-build --worktree-name review --case app.launch.identity
```

runner 不会构建 Finepin，也不会把未实现的场景当作通过。`ready` 用例需要一个已构建的应用包，脚本默认把 `FINEPIN_APP` 指向由 `scripts/build-path.sh` 解析的外置构建产物 `/Users/noisefan/code/oss/p/f/build/<worktree_name>.app`，也可以显式指定 `FINEPIN_APP`。`planned` 用例会输出 `CASE_BLOCKED` 并返回退出码 3。

## 区域工具栏与系统保存面板

![从冻结测试图渲染的区域快捷工具栏](region-toolbar.png)

非空选区松手后依次显示矩形、箭头、文字、撤销、重做、取消、打开编辑器、保存到文件夹、另存为、复制。保存到文件夹会在桌面新建 PNG，同秒重名时追加序号。另存为和 ⌘S 打开系统面板，取消面板回到原选区。保存失败可以选择其他位置。复制也可使用回车或 ⌘C。

在已登录的桌面上可运行以下 AppKit 集成测试。

```sh
bash scripts/test-toolbar.sh
bash scripts/test-region-toolbar.sh
FINEPIN_CONFIRM_SAVE_AS=1 bash scripts/test-region-toolbar.sh
```

前两条检查原生按钮、浮层布局、保存面板取消及焦点、失败重试、保存与两轮复制后的 PNG 内容。最后一条还会等待 90 秒，在面板中按 ⇧⌘G 前往终端给出的本轮临时目录，输入文件名 `Chosen.png` 并确认保存。测试核对另存为文件与默认保存文件一致，结束时清理临时目录。

集成测试从已冻结的四色图开始，使用临时输出目录和私有剪贴板。真实桌面验收还需核验菜单入口、录屏权限、实际桌面目录、跨应用焦点及系统剪贴板。下面的独立 E2E 用例覆盖实际复制链路。

## 区域截图工具栏复制

在已登录且解锁的桌面上，退出目前运行的 Finepin，确认签名候选应用拥有屏幕录制权限，并给运行测试的程序授予辅助功能权限。独占桌面的鼠标、键盘和剪贴板后，运行：

```sh
bash scripts/build.sh
bash scripts/check.sh
FINEPIN_E2E_ARTIFACTS=/path/to/results bash scripts/e2e.sh --case capture.region.toolbar-copy
```

用例从菜单栏打开截图，在固定色块窗口拖出选区并点击可见的「复制」按钮。浮层关闭后，独立进程的窗口用 Cmd+V 接收 PNG，验证所有像素、尺寸和不透明度。第二轮更换色块位置，验证立即重开和粘贴新内容。两轮粘贴的 PNG 都会保存在结果目录。若省略 `FINEPIN_E2E_ARTIFACTS`，runner 使用临时目录并在步骤日志中打印路径。

## Finepin 编辑器

![编辑器中的两个矩形与撤销工具栏](editor.png)

区域工具栏的打开编辑器按钮和 ⌘O 都会把冻结选区交给原生编辑器。窗口预览的 ⌘O 交接整张窗口合成图。拖动绘制矩形，用 ⌘Z、⇧⌘Z 撤销和重做。⌘C 或回车复制，⌘S 保存到桌面，⇧⌘S 另存为。成功输出会关闭编辑器。按 Esc 或关闭窗口会放弃当前编辑。一次保留一个编辑窗口，重复从菜单发起截图会将它恢复到前台。

`bash scripts/test-region-toolbar.sh` 会在区域工具栏检查后继续验证原生编辑器。它使用实际 AppKit 窗口和有白底及阴影标记的测试合成图，检查浮层退出、画布焦点、两次绘制、撤销重做分支、最小化重入、输出、保存失败、关闭和下一次截图。可选的交互检查需要在已解锁桌面运行。

```sh
FINEPIN_CONFIRM_EDITOR=1 bash scripts/test-region-toolbar.sh
```

按终端提示点击打开编辑器，在画布拖出一个矩形，按 ⌘Z、⇧⌘Z，再按 Esc。测试会继续运行到保存失败后弹出的另存为面板。用 ⇧⌘G 打开日志中给出的临时目录，保存为 `Editor.png`，测试将对比导出内容。

上述检查从固定图像开始。真实录屏、菜单入口、系统剪贴板、原应用焦点恢复和多屏仍需单独验收。文字草稿交接可用下方独立的受控场景验证。

## 矩形标注

![区域快捷操作中已选中的矩形与颜色、线宽面板](rectangle.png)

点击矩形图标开始绘制。快捷操作中拖动圆点调整线宽，编辑器中使用滑块。默认红色 4 px，下一笔沿用本次截图的当前颜色和线宽。图中的旧笔仍为红色，绿色虚线与白底八个操控点表示已选中，绿色也是下一笔的颜色。保存和复制只输出已提交的描边。

拖动描边移动矩形，拖动操控点调整大小。按住 Shift 新建正方形或等比拖动角点，可以跨过固定点翻转。按 Delete 删除，拖动中按 Esc 取消当前手势。撤销或重做可以从快捷操作延续至编辑器。

```sh
FINEPIN_CONFIRM_RECTANGLE=1 bash scripts/test-region-toolbar.sh
```

待终端提示后，在截图选区中绘制矩形、移动、缩放、撤销缩放，再点打开编辑器。重做缩放，删除选中矩形并按 Esc 关闭。测试还会用固定图案核对保存和私有剪贴板的完整 PNG 像素，包括旧位置和操控点所在位置。

## 箭头标注

![区域快捷操作中的混合标注](arrow.png)

矩形和箭头有各自的颜色与线宽，默认都是红色 4 px。箭头由拖动起点指向终点。拖动线身或两翼可移动整笔，拖动两端的圆点只调整该端，越过另一端会翻转方向，落在另一端则保留原图。按 Delete 删除当前选中的标注。

![编辑器中交接并重做后的同一箭头](arrow-editor.png)

```sh
FINEPIN_CONFIRM_ARROW=1 bash scripts/test-region-toolbar.sh
```

等待终端提示，先画矩形，再选箭头并向右画一笔。拖线身移动箭头，将箭尖拖到起点左侧，撤销该次调整后点打开编辑器。重做翻转，删除箭头，关闭编辑器。测试检查方向、样式、图层顺序和历史。固定图案的复制、保存与编辑器输出还会检查旧位置、线身与箭翼的颜色，跳过抗锯齿边缘，所有像素都检查不透明度。

## 文字标注

![选区中正在编辑的两行文字](text.png)

在快捷操作或编辑器中点击 A，在图内单击输入，Return 换行，Esc 结束本条编辑。点击选择文字，双击原地重编。编辑中使用 ⌘A、⌘C、⌘X、⌘V 操作文本，⌘Z 按整条标注撤销，截图保存快捷键暂停，仍可点击工具栏输出。选中已提交文字后可改色、调整字号或按 Delete 删除。默认红色 24 pt，支持 8–144 pt。

![保留字符选区和输入焦点的编辑器](text-editor.png)

```sh
FINEPIN_CONFIRM_TEXT=1 bash scripts/test-region-toolbar.sh
```

等待终端提示，点击打开编辑器，直接按 ⇧X 替换已选中的表情符号。若 X 带组词下划线，先按 Esc 验证恢复表情及选段，再按 ⇧X 和 Return 确认。最后按 Esc 提交。测试还会检查多行内容、文字快捷键与图像输出隔离、输入法组合快照、缩放、混合图层、失败重试及 PNG 内容。受控的 `setMarkedText` 场景与当前系统输入法实测分开记录。

## 窗口截图计划

窗口截图用例已经列入清单，覆盖预选、Shift 多选、完整窗口像素、遮挡与跨屏、阴影与白底、复制/保存/编辑器输出以及关闭或失败恢复。它们在对应的桌面步骤可执行前保持 `planned`。

窗口用例不能用屏幕裁剪代替完整窗口图，也不能把宿主权限探针当作 Finepin.app 的 TCC 授权。桌面验收需要记录窗口命中、跨屏缩放、输出文件和剪贴板读回、Finepin 编辑器接收的完整窗口合成图，以及失败后的焦点和会话清理。
