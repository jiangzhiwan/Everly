# AdminConsole 使用说明

Everly 运维台（macOS 原生 App，SwiftUI），替代原先需要在 Supabase 网页端完成的日常运营操作。

## 打开工程

```
open /Users/jiangzhiwan/Desktop/Everly/AdminConsole/AdminConsole.xcodeproj
```

Xcode 内直接 `⌘R` 运行（Debug 配置，macOS 14+，本机 ad-hoc 签名，无需开发者账号）。

## 首次配置

首次启动会进入引导页，需要填三样东西（均来自 Supabase 网页端）：

| 凭证 | 获取位置 | 用途 |
|------|----------|------|
| 项目 Ref | 项目设置 → General | API 路径（已预填 `ffkzzrzxfsquvjrvdkll`） |
| service_role key | 项目设置 → API → service_role | Auth 管理 / Storage / 调用 Edge Function |
| Management API PAT | 账号头像 → Access Tokens → Generate new token | 执行 SQL、查日志、改 Auth 全局配置 |

凭证保存在 `~/Library/Application Support/EverlyOps/config.json`，权限 0600，不进 git、不上传。

## 功能模块

### 统计看板
用户总数 / 7 日新增 / 活跃订阅 / 30 天积分消耗；近 14 天新增用户与 AI 请求柱状图；订阅计划分布；AI 请求状态统计。

### 用户管理
- 用户分页列表（Auth Admin API），本页内按邮箱 / UUID 搜索
- 详情页：UUID、UID（account_uids）、封禁状态、profile 信息、余额、订阅
- 操作：封禁（1/7/30 天/永久）/ 解封、手动确认邮箱、生成密码重置链接（复制给用户）、直接设置新密码、查看与吊销会话（单条 / 全部）
- 删除账号：直接走 Auth Admin 删除（与 App 内 delete-account 函数最终执行的 Admin API 调用一致，级联清除全部数据），需输入用户邮箱二次确认

### 数据浏览
覆盖 `public.profiles` 与 `everly_private` 全部表（私有 schema 通过 Management API SQL 读写）。支持：按列模糊搜索、分页、行编辑（主键锁定）、新增行（生成的 INSERT 可自由修改）、删除行（弹确认）。

### 积分与订阅
- 按 **邮箱前缀 / 7 位 UID / UUID** 搜用户
- 发放积分：走 `everly_private.grant_credits`（与 App 完全同一条记账路径，幂等、类型校验）；signup/purchase 永不过期，subscription 必填过期时间
- 扣减积分：事务内 FIFO 扣减 + 写入 `credit_ledger`（entry_type=adjustment），不足时整笔回滚
- 订阅管理：`admin_simulate_subscription` 支持 激活 / 升级 / 排期降级
- 额度记录与最近 30 条流水

### 邮件与公告

- 「普通公告」支持保存草稿、发布和撤下。用户在「我的 → 邮件与公告」查看。
- 「站内邮件」可附带积分和桃心币。可发送给全体用户、指定用户 UUID，或按注册日期、有效会员档位和用户等级筛选。多项条件同时生效，名单在发布时确定，已发送的邮件可查看。收件人打开邮件后点击「领取」，同一封邮件的两种奖励一起结算，每位收件人限领一次。
- 「活动公告」支持设置开始与结束时间、预先发布和撤下。活动有效期内，在登录后的每次 App 冷启动时展示。多条同时生效时，按发布时间从新到旧逐条展示。普通关闭只结束当前启动的展示。「今日不再弹出」按账号和公告保存，以北京时间跨日。
- 管理台里的日期及活动时段按当前 Mac 时区录入。发布前应用 `supabase/migrations/202611240003_operations_messages.sql`，并让用户更新到支持站内邮件奖励和活动弹层的 iOS 版本。

### SQL 控制台
- **默认只读模式**：写语句（insert/update/delete/drop/alter/create/truncate/grant 等）会被关键字拦截，注释与字符串内的关键字不会误伤
- **全权限模式**：切换时弹确认框；编辑器内检测到写关键字会标红提示
- 结果动态表格展示；内置常用查询/修改模板；保留最近 50 条执行历史

### Edge Functions
函数列表（状态、verify_jwt）；以 service_role 身份手动调用（可编辑 JSON body）；查询平台日志（edge/api/db/auth/storage 五个来源，1h–3d 窗口，点行看完整 metadata）。

### 存储
Bucket 列表 / 新建 / 删除；对象按目录浏览、上传（可多选）、下载、删除（弹确认）。

### Auth 配置
常用字段表单化：禁止新注册、邮件自动确认、SMTP 发送间隔、OTP 有效期、邮件速率上限；其余字段通过原始 JSON 补丁 PATCH；带完整配置只读快照。

## 防护规则汇总

1. 普通编辑直接生效；删除 / 封禁 / 吊销会话 / 删 bucket / 删对象均弹确认框
2. 删除账号、删除 bucket 需**输入确认文字**二次确认
3. SQL 默认只读，全权限需确认后开启，高危语句编辑时即时标红
4. 发放积分一律走已有 RPC，杜绝手写 balance

## 已知边界

- Management API 日志端点（logs.all）依赖 Supabase 平台侧的 logflare SQL 形状，若平台改动导致报错，以报错信息为准并在网页端核对
- 用户详情页定位用户走分页遍历（GoTrue admin API 无按 id 直查的公开封装），用户量极大时首页加载慢属预期
- verify_jwt=true 的函数不能模拟用户身份调用（如 delete-account 需要用户本人 token），此类操作请走用户管理模块的对应功能
