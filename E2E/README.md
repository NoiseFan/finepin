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

非空选区松手后依次显示取消、打开编辑器、保存到文件夹、另存为、复制。保存到文件夹会在桌面新建 PNG，同秒重名时追加序号。另存为和 ⌘S 打开系统面板，取消面板回到原选区。保存失败可以选择其他位置。复制也可使用回车或 ⌘C。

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

上述检查从固定图像开始。真实录屏、菜单入口、系统剪贴板、原应用焦点恢复和多屏仍需单独验收。快捷操作目前没有文字草稿输入，文字交接未执行。

## 窗口截图计划

窗口截图用例已经列入清单，覆盖预选、Shift 多选、完整窗口像素、遮挡与跨屏、阴影与白底、复制/保存/编辑器输出以及关闭或失败恢复。它们在对应的桌面步骤可执行前保持 `planned`。

窗口用例不能用屏幕裁剪代替完整窗口图，也不能把宿主权限探针当作 Finepin.app 的 TCC 授权。桌面验收需要记录窗口命中、跨屏缩放、输出文件和剪贴板读回、Finepin 编辑器接收的完整窗口合成图，以及失败后的焦点和会话清理。
