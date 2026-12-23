# BuildSmart 测试报告

**日期：** 2026-11-14（Asia/Singapore）
**测试版本：** GitHub commit `f2879aa`
**线上网站：** https://xkin248.github.io/Construction-management-system-empowered-by-AI/
**部署状态：** GitHub Pages 部署成功

## 1. 测试结论

本轮已完成后端自动回归测试、Flutter 静态分析和 GitHub Pages release build。已确认的权限、审核状态与同步问题已修复。

**目前状态：可进入人工验收测试，但尚未等同于真实现场正式验收通过。**

相机、GPS 围栏、Firebase、Supabase 文件预览下载及 Android 强杀恢复，仍必须由人工在真实浏览器/Android 模拟器或真机完成验证。

## 2. 自动测试结果

| 范围 | 命令/方式 | 结果 |
|---|---|---|
| 后端完整测试 | `python -m pytest -q -rA` | PASS — 无失败案例 |
| 新增考勤权限回归 | 未登入、工人、主管访问 attendance summary / weekly stats | PASS |
| 文件跨主管隔离 | 第二名主管列出、下载、编辑、删除他人项目文件 | PASS — 已拒绝 |
| Approved 任务状态 | Worker task board、完成统计、同步更新时间 | PASS |
| Python 编译检查 | `python -m compileall app` | PASS |
| Flutter 静态分析 | `flutter analyze` | PASS |
| Web release build | GitHub Actions Build Flutter Web | PASS |
| GitHub Pages 部署 | GitHub Actions Deploy to GitHub Pages | PASS |

## 3. 已修复项目

| ID | 修复内容 | 验证方式 |
|---|---|---|
| FIX-01 | 考勤 Today、指定工人 Today、Weekly Stats 需要登入，并限制到主管自己的项目 | 自动权限回归测试 |
| FIX-02 | 文件 upload/list/download/update/delete 按当前主管所属项目限制 | 自动跨主管文件测试 |
| FIX-03 | `approved` 与旧 `completed` 一律视为任务完成 | 自动 worker task board 测试 + 后端回归 |
| FIX-04 | Approved 任务不会进入 AI Auto-Assign 的可重新派工清单 | 后端状态逻辑测试 |
| FIX-05 | 工人完成照片使用认证请求读取 | Flutter 静态检查；需人工打开图片确认 |
| FIX-06 | Worker task sync 使用稳定更新时间，避免每次轮询都回传完整资料 | 自动 sync 回归测试 |
| FIX-07 | Attendance 页面显示实际选中的项目名称 | Flutter 静态检查；需人工切换项目确认 |
| FIX-08 | Worker task board 明确标示为规则式工作指引，不再宣称实时 AI confidence | 代码审查 + Flutter 静态检查 |

## 4. 必须人工测试（未可由自动测试替代）

请使用 [MANUAL_UAT_CHECKLIST_ZH.md](MANUAL_UAT_CHECKLIST_ZH.md) 逐项勾选。以下为上线前优先项：

- [ ] **R01** 工人提交照片 → 主管 Approve → 工人任务进入 Completed。
- [ ] **R02** Approved 任务在 Dashboard、项目详情、AI prediction 显示正确。
- [ ] **R03** 主管与工人都能打开完成照片。
- [ ] **R04** Reject 不填写理由时被阻止。
- [ ] **R05** 无痕/登出后不能查看考勤资料。
- [ ] **R06** 切换 Project A/B 时 Tasks、Workers、Attendance、Files 同步。
- [ ] **R07** 错误密码保留表单内容并显示错误。
- [ ] **R08** Android 强杀重开保持登入；Logout 后必须回 Login。
- [ ] **G01–G08** GPS 围栏、相机自拍、拒绝权限、围栏外打卡。
- [ ] **F01–F08** 图片/PDF 上传、预览、下载、删除、跨项目隔离、断网重试。

## 5. AI 功能说明

当前 AI Auto-Assign 以可解释规则为主：项目范围、required skill level、trade/specialty 和候选条件。它会在资料不完整时拒绝/提示，而不是随机派工。

目前**不承诺**按距离、未来排程、实际工作量、工人偏好或生产效率进行智能预测。这些属于下一阶段的 AI 能力，不应被写成已完成测试项。

## 6. 上线建议

自动测试已通过，但在以下项目全部通过前，建议不要把版本交给真实工地使用：

1. R01–R08 全部通过；
2. GPS 围栏内/外与相机自拍通过；
3. 文件上传、预览、下载、跨项目权限通过；
4. 至少以两名主管、两名工人完成一次权限隔离测试。

## 7. 问题回报格式

```text
案例编号：例如 R03
严重性：P0 / P1 / P2
环境：网页 / Android；本地 / 线上；设备与浏览器版本
帐号角色：主管 / 工人（不要写密码）
项目、任务或文件 ID：
操作步骤：
预期结果：
实际结果：
发生时间与网络状态：
截图或录屏：
是否可重复：每次 / 偶尔 / 一次
```

## 8. 增量验证：trade 治理与 supervisor 升降级（2026-12-18 至 2026-12-19）

**验证期间：** 2026-12-18 至 2026-12-19（Asia/Singapore）
**后端版本：** GitHub commit `ba8a406`（`feat(trade): guard trade writes and add supervisor skill-level endpoint`）
**前端样式修正：** commit `f891196`（考勤卡片等级行按钮右对齐）
**线上 `/health` revision：** `ba8a40680c36e66b34f220cbaaa655d07b9f8095`，version 1.28.0，database ok

**本节结论：** 下列项目全部 PASS。所有条目均来自实际执行输出、线上接口返回或生产库复核结果，未包含推测数据。

### 8.1 生产库 trade 值归一

| 项目 | 结果 |
|---|---|
| 更新总行数 | 115 行（`workers` 75 行、`tasks` 40 行） |
| 收尾单条 | `task_id=20`「fixing plumbing」由 `plumbing` 更新为 `skilled worker`（`UPDATE ... WHERE task_id=20 AND trade='plumbing'`，RETURNING 1 行） |
| 事务方式 | 单事务 UPDATE + RETURNING，COMMIT 后再次复核；未执行任何 DDL |
| 行数变化 | 更新前后行数不变 |
| 数据完整性 | 非 trade 列指纹一致（除 trade 外各列内容未被改动） |
| `workers` 最终分布（100 行） | skilled 28 / foreman 25 / semi 24 / general 23 |
| `tasks` 最终分布（54 行） | general 14 / semi 14 / skilled 14 / foreman 10 / NULL 2 |
| 非规范取值 | 归零，无残留 |

说明：

- `tasks` 中 2 行 trade 为 NULL（`task_id=1` Foundation Pile Driving — Block B、`task_id=22` Worker App Test Task），原值即为空，本次未补值，属预期保留。
- 归一前已存在的多重写法（`general_worker`、`semi_skilled_worker`、`skilled_worker`、`electrician`、`Electrical`、`welder`、`scaffolder` 等）统一映射为四类规范取值。
- 改动前已导出备份：`trade_cleanup_backup_20261218_194108.json`、`trade_normalise_backup_20261218_202304.json`、`trade_normalise_snapshot_20261218_202304.json`、`task20_trade_backup_20261218_231021.json`。

### 8.2 前端 trade 展示兜底

| 文件 | 位置 | 改动 | 结果 |
|---|---|---|---|
| `lib/widgets/supervisor/attendance_log_card.dart` | 等级行 | `TradeLevels.label` 改为 `TradeLevels.strict(...) ?? '—'` | PASS |
| `lib/widgets/tasks/assign_worker_tile.dart` | 第 25 行 | 同上 | PASS |
| `lib/widgets/tasks/task_card.dart` | 第 556 行 | 同上 | PASS |

- 三处均为展示层兜底：仅解析四类合法取值，非法或缺失值显示 `—`，不再把脏值直接打印到界面。
- 静态分析：`flutter analyze --no-pub` → error 0 / warning 0（历史 info 项未新增）。

### 8.3 后端 skill-level 接口与回归测试

| 项目 | 内容 |
|---|---|
| 接口 | `PATCH /api/supervisor/workers/{worker_id}/skill-level` |
| 请求体 | `{"direction": "promote" \| "demote"}` |
| 成功响应 | `worker_id`、`name`、`trade`、`previous_trade` |
| 鉴权 | 沿用 supervisor 登录态，并校验所属 project 范围 |
| 用例文件 | `tests/test_supervisor_skill_level.py`（新增 17 个用例，`--collect-only` 采集到 17 个） |
| 全量回归 | `pytest tests -q` → 256 passed |

错误分支覆盖：非法 `direction` 由 Pydantic 返回 422；foreman 再升级 / general worker 再降级返回 422；未知 worker 返回 404；跨 project、无 project、非 supervisor 返回 403；匿名返回 401。

### 8.4 线上部署与接口实测

| 验证项 | 结果 |
|---|---|
| 推送远端 main | PASS — 远端 main = `ba8a406` |
| Render 部署 | PASS — `/health` revision = `ba8a40680c36e66b34f220cbaaa655d07b9f8095`，version 1.28.0，database ok |
| OpenAPI 路由 | PASS — 78 paths，包含 `/api/supervisor/workers/{worker_id}/skill-level` |
| 主管账号登入 | 200，`user_type` = supervisor |
| promote 实测 | 200 — `worker_id=12` 由 `semi skilled worker` → `skilled worker` |
| demote 实测 | 200 — 由 `skilled worker` → `semi skilled worker` |
| 数据复原 | 已复核，worker 12 恢复原值 |
| 工人账号越权 | 403 — `This feature is only available to Site Supervisor accounts` |

### 8.5 客户端验收（模拟器）

| 项目 | 结果 |
|---|---|
| 产物 | `build/app/outputs/flutter-apk/app-debug.apk` |
| 字节数 | 265,203,986 |
| 修改时间 | 2026-12-19 01:18:01 |
| SHA-256 | `93AD7A8107F906400188A78005DFE1F11AEDE63DF1A5B4783CEF3D817A6D2020` |
| 模拟器环境 | AVD Pixel_7 / `emulator-5554` / Android 14 |
| 往返验证 | PASS — 以 `BuildSmart_Test` 项目完成一次主管端往返操作 |
| 布局告警 | 0 条 `RenderFlex overflowed` |

说明：本项为人工在模拟器上完成的操作验证，未纳入自动回归脚本。

### 8.6 本节同时修正的遗留问题

| 问题 | 处理方式 | 结果 |
|---|---|---|
| 任务卡片仍显示旧值 `plumbing` | 展示统一走 `TradeLevels.strict(...) ?? '—'`；数据库侧 `task_id=20` 已归一为 `skilled worker` | PASS |
| 考勤卡片升降级按钮随等级文字长度漂移 | 等级文本容器由 `Flexible` 改为 `Expanded`，按钮组固定贴在该行右端 | PASS |

按钮右对齐改动仅涉及 `attendance_log_card.dart` 一处语义变更，字号 12.5、`TextOverflow.ellipsis`、间距 6/4、颜色、按钮尺寸 26×24 与三语文案均未改动。

### 8.7 本节未覆盖的范围

- 本次 trade 归一为数据修正，未执行任何 DDL，也未新增迁移脚本。
- 相机、GPS 围栏、Firebase、强杀重开恢复等项仍未由自动测试覆盖，相关要求沿用第 4 节的人工验收清单。
- 升降级功能在模拟器与线上接口层完成验证，未在真机现场环境复测。
