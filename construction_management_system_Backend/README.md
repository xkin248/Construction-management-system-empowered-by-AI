# BuildSmart 后端服务说明（construction_management_system_Backend）

FastAPI + SQLAlchemy 后端，提供认证、项目、工人、GPS 考勤、任务、问题、安全事件、日报、文件、通知、AI 辅助等 API。

本文档描述**当前代码实际行为**（含本轮安全加固），部署前请与 `.env.example` 对照阅读。

---

## 1. 快速启动

```bash
cd construction_management_system_Backend
pip install -r requirements.txt
python init_db.py                # 建表
uvicorn app.main:app --reload    # 本地开发
```

- Swagger UI: `http://localhost:8000/docs`
- ReDoc: `http://localhost:8000/redoc`

容器部署使用仓库内 `Dockerfile`，对外端口由 `PORT` 决定（默认 8000）：

```bash
docker build -t buildsmart-backend .
docker run -p 8000:8000 --env-file .env buildsmart-backend
```

---

## 2. 部署约束：单 worker 是硬要求

`Dockerfile` 的启动命令**固定**为 `--workers 1`：

```
uvicorn app.main:app --host 0.0.0.0 --port ${PORT:-8000} --workers 1
```

原因（见 `app/rate_limit.py`、`app/scheduler.py` 顶部说明）：

1. **限流计数器在进程内存**。`SlidingWindowLimiter` 用进程内的滑动窗口保存命中记录，多 worker 时每个进程各持一份副本，每条配置限额会被放大为 `limit × worker 数`。
2. **后台 scheduler 每个 worker 各起一个线程**。`start_scheduler()` 在 `app/main.py` 的 lifespan 中调用，若 N 个 worker，就有 N 个 sweeper 线程同时扫库。
3. 多 worker 启动时，`app.rate_limit.warn_if_multi_worker()` 会检查 `WEB_CONCURRENCY` 与命令行 `--workers/-w`，在导入期打印告警日志，但**不会拒绝启动**。

**扩 worker 的前置条件（当前尚未实现）**：

- 把限流计数器迁移到共享存储（数据库或 Redis），并移除进程内状态；
- 为 sweeper 增加 leader election（或改用外部定时任务），避免 N 个线程重复扫描；
- 完成后才能调整 `--workers`。通知去重已有数据库层兜底（见第 8 节），但不等于限流与调度安全。

---

## 3. 环境变量

### 3.1 基础

| 变量 | 默认值 | 说明 |
|---|---|---|
| `DATABASE_URL` | `sqlite:///./construction_management.db` | 数据库连接串；非 sqlite 时使用 `connect_timeout=10` 快速失败 |
| `SECRET_KEY` | 开发默认串（仅 dev） | JWT 签名密钥；生产必须 ≥ 32 字符且不等于内置默认值，否则启动即报错 |
| `ALGORITHM` | `HS256` | JWT 算法 |
| `APP_ENV` | `development` | 取值 `production` / `prod` 时启用生产配置校验 |
| `ACCESS_TOKEN_EXPIRE_MINUTES` | `720`（12 小时） | access token 有效期。token 本身不可单独吊销，因此该时长即设备丢失后的最坏暴露窗口；改密/删号会通过 `token_version` 立即失效旧 token。**注意**：本地 `.env` 或部署平台环境变量会覆盖此默认值，若显式写成 `10080` 则等于恢复 7 天的旧行为，需一并核对 |
| `STORAGE_BACKEND` | 未设置（默认云存储）；`local` 为本地存储 | 模拟器/离线测试用 |

### 3.2 CORS

| 变量 | 默认值 | 说明 |
|---|---|---|
| `CORS_ALLOWED_ORIGINS` | 代码兜底值为 `https://construction-management-system-empowered.onrender.com`（与 `.env.example` 一致），不再是 `*` | 逗号分隔的浏览器 origin 列表。Flutter 原生请求不带 `Origin` 头，只有 Web 构建需要配置 |

- `app/main.py` 中 `allow_credentials=True`，`allow_methods` 为显式列表 `GET/POST/PUT/PATCH/DELETE/OPTIONS`，`allow_headers` 为显式列表 `Authorization/Content-Type/Accept/Origin/X-Requested-With/X-Request-ID`，不再使用 `["*"]`。
- **生产（`APP_ENV=production`）启动校验**：`validate_production_settings()` 会在 origins 为空或包含 `*` 时直接抛 `RuntimeError`，同时校验 `SECRET_KEY`。开发环境不做该校验。

### 3.3 认证 / Supabase OTP

| 变量 | 默认值 | 说明 |
|---|---|---|
| `SUPABASE_URL` | 空 | Supabase 项目 URL |
| `SUPABASE_PUBLISHABLE_KEY` | 空 | 前端/OTP 发送使用 |
| `SUPABASE_SECRET_KEY` | 空 | 仅服务端，作为部署兼容兜底 |
| `SUPABASE_OTP_EXPIRES_IN_SECONDS` | `3600` | **仅作文档性标注**，不控制 Supabase 侧真实过期时间 |

**Supabase 控制台必须配置**：Confirm sign up 与 Magic link/OTP 两个邮件模板都要包含 `{{ .Token }}`，否则注册/重置流程收不到 6 位数字码（默认模板只发“Your sign-in link”，客户端无法使用）。OTP 由 Supabase 校验，首次使用成功后即失效；后端另外对**验证失败**次数计入邮箱维度限流。

可直接粘贴的模板正文（两个模板都换成这段，只发码不发链接）：

```html
<h2>BuildSmart verification code</h2>
<p>Your 6-digit verification code is:</p>
<p style="font-size:28px;font-weight:700;letter-spacing:6px">{{ .Token }}</p>
<p>The code expires in 1 hour and can be used only once.</p>
```

- 入口：Dashboard → Authentication → Emails（旧版为 Auth Settings → Email Templates）。
- 内置 SMTP 限速很低（每小时数封），演示前建议配置自定义 SMTP，否则会命中 Supabase 的全局限流并返回 429。
- 后端代码侧无需改动：`app/supabase_auth.py` 调 `POST /auth/v1/otp` 发码、`POST /auth/v1/verify`（`type=email`）验码，模板只要包含 `{{ .Token }}` 即闭环。

### 3.4 考勤防作弊

| 变量 | 默认值 | 说明 |
|---|---|---|
| `ATTENDANCE_PHOTO_MAX_AGE_MIN` | `10` | 自拍拍摄时间早于该分钟数即判定为相册旧图，拒绝 |
| `REJECTED_ATTENDANCE_PHOTO_RETENTION_DAYS` | `7` | 被拒绝考勤记录的照片保留天数，到期只删照片、保留记录行 |
| `FENCE_LEAVE_TOLERANCE_MIN` / `HEARTBEAT_INTERVAL_MIN` | `10` / `15` | 出围栏自动取消容差、前端定位上报间隔 |

Approximate GPS is accepted. The reported coordinates must still be inside the configured project radius; GPS uncertainty does not expand the fence.

### 3.5 限流

| 变量 | 默认值 |
|---|---|
| `RATE_LIMIT_ENABLED` | `1`（设为 `0/false/off/no` 关闭整层，测试套件使用） |
| `LOGIN_FAIL_LIMIT_PER_IP` / `LOGIN_FAIL_WINDOW_SECONDS` | `15` / `300` |
| `LOGIN_FAIL_LIMIT_PER_EMAIL` / 窗口同上 | `8` / `300` |
| `OTP_REQUEST_LIMIT_PER_EMAIL` / `OTP_REQUEST_WINDOW_SECONDS` | `5` / `900` |
| `OTP_REQUEST_LIMIT_PER_IP` / 窗口同上 | `20` / `900` |
| `PASSWORD_RESET_LIMIT_PER_IP` / `PASSWORD_RESET_WINDOW_SECONDS` | `10` / `900` |
| `PASSWORD_RESET_VERIFY_LIMIT_PER_EMAIL` / 窗口同上 | `10` / `900` |
| `REGISTRATION_LIMIT_PER_IP` / `REGISTRATION_WINDOW_SECONDS` | `10` / `3600` |

### 3.6 通知调度

| 变量 | 默认值 | 说明 |
|---|---|---|
| `ENABLE_NOTIFY_SCHEDULER` | `1` | 设为 `0` 不启动 sweeper 线程（测试/CI） |
| `NOTIFY_SWEEP_INITIAL_DELAY_SECONDS` | `120` | 进程启动后首次扫描延迟 |
| `NOTIFY_SWEEP_INTERVAL_SECONDS` | `1800` | 扫描周期（30 分钟） |

---

## 4. 限流策略

`app/rate_limit.py` 为公开认证接口提供进程内滑动窗口限流，两类策略语义不同：

- **只统计失败**（登录）：请求前 `check()` 判断是否已达上限，失败后再 `record()` 计数；成功后清空该邮箱的失败计数。正常用户不会被误限。
- **每次调用都计数**（OTP 申请、密码重置、注册）：这些接口会触发 Supabase 发信，必须按调用次数限制，防止刷爆邮箱。
- **验证失败也计数**：`/password/reset` 把 Supabase 验证失败记到 `password_reset_verify_email` 与 `password_reset_ip`；`/register/worker` 的验证码失败记到 `otp_request_email`。即"猜码"同样受邮箱维度限流。
- 超限统一返回 **429**，并带 `Retry-After` 头（由限流器计算剩余等待秒数）。
- 客户端地址优先取 `X-Real-IP`（Render 反代自带、不可伪造），退化取 `X-Forwarded-For` 首跳，最后取 socket 地址。伪造该头只会转移限流桶，不会扩大已认证权限范围。

---

## 5. 文件上传与分类

`app/file_service.py` / `app/file_categories.py` / `app/routers/files.py`：

- **大小上限** `MAX_FILE_SIZE = 50 MB`；分块写入 `CHUNK_SIZE = 1 MB`。
- **流式落盘**：先写 `xxx.part`，成功后 `os.replace()` 原子改名；中途失败、超限、空文件都会清理临时文件，不留半成品。
- **chunked 上传**：`UploadFile.size` 为 `None` 时按实际读取字节累计判断，超 50MB 返回 400；读到 0 字节返回 `Uploaded file is empty`。
- **magic bytes 嗅探**：读取头部 32 字节判定真实类型（PDF/PNG/JPEG/GIF/OLE/ZIP/DWG/WEBP），客户端声明的 MIME 只有"与字节一致"才被采纳；声明与内容族不匹配返回 **400**。`txt/csv/md` 是唯一无魔数的家族，仅凭扩展名 + 文本 MIME 放行。允许类型：PDF、DOCX、XLSX、PPTX、DOC、XLS、PPT、DWG、JPEG、PNG、GIF、WEBP、TXT。
- **分类只允许四个**：`daily_site_photo`、`drawings`、`delivery_order`、`request_for_inspection`。

| 接口 | 非法 `file_category` 行为 |
|---|---|
| `POST /api/files/upload` | 422（`normalise()` 抛错） |
| `GET /api/files?file_category=` | 422 |
| `PUT /api/files/{id}` | 400 |

说明：`normalise()` 仍接受历史别名（`photos`/`attachment`/`documents`/`delivery`/`inspection` 等）并映射到四个现行分类，以兼容旧客户端与历史数据；未知值一律报错，不会静默生成第五个分类。上传未指定分类时按 MIME/文件名推断，兜底为 `drawings`。

---

## 6. 认证与 JWT 撤销

- access token payload 含 `tv`（token version）：`{"sub", "user_type", "exp", "tv"}`。
- `cu()` 对 manager/worker 校验 `tv` 与库中 `token_version` 一致，不一致直接 **401**；旧版本签发、无 `tv` 的 token 按 `0` 处理，因此仍受校验。
- 触发 `token_version + 1` 的操作：修改密码（`routers/auth.py`）、删除工人（`routers/workers.py`）。执行后该账号所有旧 token 立即失效，无需等待 `exp` 到期。
- WebSocket 鉴权（`get_current_user_ws`）同样校验 `tv`。

---

## 7. 考勤防作弊与照片保留

`/attendance/check-in`、`/check-out` 及其主管版接口接受 `accuracy_m`、`is_mock_location`、`photo_taken_at` 三个防作弊字段，由 `_validate_anti_fraud()` 在**写库与写照片之前**校验：

| 校验项 | 触发条件 | 结果 |
|---|---|---|
| 模拟定位 | `is_mock_location = true` | 400，不写记录、不存照片 |
| 照片过旧 | `photo_taken_at < now - ATTENDANCE_PHOTO_MAX_AGE_MIN`（默认 10 分钟） | 400 |
| 照片来自未来 | `photo_taken_at > now + 2 分钟` | 400 |

- `photo_taken_at` 未传时不做时间校验，返回 `None`。
- **围栏失败与上述校验不同**：围栏不通过仍会写入 `status="rejected"` 的 `AttendanceLog` 并保留自拍，作为尝试凭证（主管可见"谁在哪试过"）。
- **照片保留策略**：`app/photo_retention.py` 的 `prune_rejected_attendance_photos()` 由 sweeper 每次扫描后调用，只删除 `status="rejected"` 且签到时间早于 `REJECTED_ATTENDANCE_PHOTO_RETENTION_DAYS`（默认 7 天）的记录所对应的照片对象，`in_photo_path` / `out_photo_path` 独立清空；**`AttendanceLog` 行永不删除**。保留天数 `<= 0` 关闭清理；清理幂等，失败只记日志不影响扫描。

---

## 8. 通知去重

- sweeper 只保留"任务逾期"扫描（`app/scheduler.py`）。
- 每条 sweeper 通知带幂等键：`overdue_dedupe_key()` 生成 `task_overdue:<task_id>:<YYYY-MM-DD>`（UTC 日）。
- `models.py` 中 `notifications.dedupe_key` 上有唯一索引 `ix_notifications_dedupe_key`；`send_notification(..., dedupe_key=...)` 插入冲突时捕获 `IntegrityError`、回滚并返回 `None`。
- 因此即使多进程并发扫描，同一天同一任务也只会产生一条逾期通知；进程内另有 `_sweep_lock` 仅用于避免同进程重复扫描。

---

## 9. 已知限制

1. 限流计数器为进程内存，**必须单 worker 运行**（见第 2 节）。
2. 无共享存储的 leader election；多 worker 下 sweeper 线程会重复扫描（去重靠数据库唯一索引兜底，但会浪费查询）。
3. `SUPABASE_OTP_EXPIRES_IN_SECONDS` 不控制 Supabase 侧有效期，需在控制台同步配置。
4. 邮件/推送通知仅预留接口。
5. `CORS_ALLOWED_ORIGINS` 的代码兜底值已从 `*` 改为真实 web origin（`https://construction-management-system-empowered.onrender.com`），避免默认配置下发通配符；生产仍必须显式配置 origin，为空或含 `*` 时启动失败。

---

## 10. 相关文档

- `docs/已实现功能范围说明书.md`：功能与接口清单
- `docs/功能更新文档.md`：v2.0 文件/AI/通知功能与部署说明
- `docs/迭代开发计划.md`：后续迭代
- `.env.example`：完整环境变量模板与逐项注释
