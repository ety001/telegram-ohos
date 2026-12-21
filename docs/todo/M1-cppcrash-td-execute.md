# M1 真机 cppcrash 复盘：td_execute 签名错误（SIGSEGV@0x1）

> 触发：用户提供 2026-11-09 真机 cppcrash 日志（`logs/cppcrash-*.log`，v0.2.0 debug）。
> 结论：**已修复（0cd0b6a，崩溃后 12 分钟内）**，本文为复盘归档；原始日志含设备指纹/Uid，
> 按仓库脱敏规则移出索引（本地保留，`logs/` 已 gitignore）。

## 崩因（日志实读）

- 一键信息：`Reason: Signal:SIGSEGV(SEGV_MAPERR)@0x0000000000000001`，
  `#00 strlen+16` ← `libtdjson.so(td_execute+32)` ← `libtdnapi.so(tdnapi_executeSync+296)`
  ← `TdClient.ets:72 execute` ← `Index.ets:180 probeTdlib` ← `aboutToAppear`。
- 调用发生在应用启动首页（M1 验收探针：`td_execute(getOption("version"))`），进程存活 2s。

## 根因

原生桥按官方 `td_json_client.h` 自声明 TDLib 四函数时，把 `td_execute` 误声明为
`const char *td_execute(int client_id, const char *request)`；而 1.8.63 的 C API 实际是
**`const char *td_execute(const char *request)`（全局函数，无 client_id）**。
JS 侧传 `clientId=1` → 机器码把 1 当作 `const char*` → `strlen((char*)0x1)` → SIGSEGV@0x1。

## 修复（0cd0b6a）

- `tdnapi_bridge.cpp`：声明改为 `const char *td_execute(const char *request)`，
  调用点去掉 clientId；`executeSync(clientId, request)` 的 JS 签名保留（clientId 忽略，兼容旧调用）。
- 四函数声明与官方头文件逐字核对。
- 现状验证：每次启动 `probeTdlib` 仍执行 `getOption(version)`，空态显示
  「TDLib 1.8.63 · connected」——2026-12-21 多次真机启动/冒烟均正常，无崩溃。

## 教训

1. 无头文件的二进制按官方头文件**逐字**声明，函数签名错误不会编译报错，只在运行时炸。
2. 崩溃现场 `strlen(小整数指针)` 是「参数错位」的典型指纹：client_id 当指针。
3. 崩溃日志属证据：分析归档进 docs，原始日志（含设备指纹/Uid）不入库——
   0cd0b6a 一时夹带进了仓库，本次已 `git rm --cached`；**历史提交中仍存在该文件**，
   若仓库转公开/正式发布，需用 git filter-repo 清史（独立操作，未执行）。

## 附：历史清理（2026-12-21 执行）

`git filter-repo --invert-paths --path logs/cppcrash-…-20261109215800762.log` 已重写全部 260 个
commit（含全部分支/tags），该文件从历史消失；`--all` 强推完成，远端 HEAD == 本地（`ea0f71e`）。
- 备份：`/data/storage/el2/base/cache/deveco/telegram-ohos-pre-filter-202612211821.bundle`（38MB，全部引用）；
- 工具：独立 venv（`…/deveco/gfr-venv`，规避 PEP 668），未污染系统 Python；
- 注意：GitHub 侧未引用对象可能暂时保留，如需彻底清除需联系 GitHub Support。
