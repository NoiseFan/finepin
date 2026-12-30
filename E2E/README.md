# Finepin E2E

这是 Finepin 的原生 macOS E2E 骨架。用例定义在 `plans.json`，runner 由 `FinepinE2E.swift` 提供，入口是 `scripts/e2e.sh`。

```sh
scripts/e2e.sh --list
scripts/e2e.sh --case app.launch.identity
scripts/e2e.sh --all
scripts/e2e.sh --build-root /tmp/finepin-build --worktree-name review --case app.launch.identity
```

runner 不会构建 Finepin，也不会把未实现的场景当作通过。`ready` 用例需要一个已构建的应用包，脚本默认把 `FINEPIN_APP` 指向由 `scripts/build-path.sh` 解析的外置构建产物 `/Users/noisefan/code/oss/p/f/build/<worktree_name>.app`，也可以显式指定 `FINEPIN_APP`。`planned` 用例会输出 `CASE_BLOCKED` 并返回退出码 3。

## 区域截图工具栏复制

在已登录且解锁的桌面上，退出目前运行的 Finepin，确认签名候选应用拥有屏幕录制权限，并给运行测试的程序授予辅助功能权限。独占桌面的鼠标、键盘和剪贴板后，运行：

```sh
bash scripts/build.sh
bash scripts/check.sh
FINEPIN_E2E_ARTIFACTS=/path/to/results bash scripts/e2e.sh --case capture.region.toolbar-copy
```

用例从菜单栏打开截图，在固定色块窗口拖出选区并点击可见的「复制」按钮。浮层关闭后，独立进程的窗口用 Cmd+V 接收 PNG，验证所有像素、尺寸和不透明度。第二轮更换色块位置，验证立即重开和粘贴新内容。两轮粘贴的 PNG 都会保存在结果目录。若省略 `FINEPIN_E2E_ARTIFACTS`，runner 使用临时目录并在步骤日志中打印路径。

## 窗口截图计划

窗口截图用例已经列入清单，覆盖预选、Shift 多选、完整窗口像素、遮挡与跨屏、阴影与白底、复制/保存/编辑器输出以及关闭或失败恢复。它们在对应的桌面步骤可执行前保持 `planned`。

窗口用例不能用屏幕裁剪代替完整窗口图，也不能把宿主权限探针当作 Finepin.app 的 TCC 授权。当前 Cmd+O 只打开系统注册的默认图像编辑器，Finepin editor host 和 `AnnotationHandoff` 消费路径尚未实现，相关断言保持 `planned`。真实桌面验收需要记录窗口命中、跨屏缩放、输出文件和剪贴板读回、系统编辑器读取的同一 PNG，以及失败后的焦点和会话清理。
