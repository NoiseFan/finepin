# Finepin E2E

这是 Finepin 的原生 macOS E2E 骨架。用例定义在 `plans.json`，runner 由 `FinepinE2E.swift` 提供，入口是 `scripts/e2e.sh`。

```sh
scripts/e2e.sh --list
scripts/e2e.sh --case app.launch.identity
scripts/e2e.sh --all
scripts/e2e.sh --build-root /tmp/finepin-build --worktree-name review --case app.launch.identity
```

runner 不会构建 Finepin，也不会把未实现的场景当作通过。`ready` 用例需要一个已构建的应用包，脚本默认把 `FINEPIN_APP` 指向由 `scripts/build-path.sh` 解析的外置构建产物 `/Users/noisefan/code/oss/p/f/build/<worktree_name>.app`，也可以显式指定 `FINEPIN_APP`。`planned` 用例会输出 `CASE_BLOCKED` 并返回退出码 3。

当前基线只有启动身份场景可以执行。窗口截图用例已经列入清单，覆盖预选、Shift 多选、完整窗口像素、遮挡与跨屏、阴影与白底、复制/保存/编辑器输出以及关闭或失败恢复。它们在真实窗口入口、Screen Recording、桌面会话和相应输出接线完成前保持 `planned`。runner 会为这些用例输出 `CASE_BLOCKED` 并返回退出码 3，`--all` 会继续发现其余用例，只有实际执行的 `ready` 用例才会输出 `CASE_PASS`。

窗口用例不能用屏幕裁剪代替完整窗口图，也不能把宿主权限探针当作 Finepin.app 的 TCC 授权。当前 Cmd+O 只打开系统注册的默认图像编辑器，Finepin editor host 和 `AnnotationHandoff` 消费路径尚未实现，相关断言保持 `planned`。真实桌面验收需要记录窗口命中、跨屏缩放、输出文件和剪贴板读回、系统编辑器读取的同一 PNG，以及失败后的焦点和会话清理。
