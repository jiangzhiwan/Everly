# Everly Supabase 后端配置指南(逐步操作)

本文带你从零配置好 Everly 的 Supabase 后端。共 8 步，每一步都有明确的操作位置和验证方法。全部配置完成后，把第 8 步收集的两个值发给 Claude,即可开始客户端实现。

> 术语:Dashboard = https://supabase.com/dashboard 打开的管理网页;SQL 编辑器 = Dashboard 左侧「SQL Editor」;表编辑器 = Dashboard 左侧「Table Editor」。

---

## 第 1 步:创建 Supabase 项目

1. 打开 https://supabase.com/dashboard 并登录(如果还没有账号，先注册一个，用你常用邮箱即可)。
2. 点击「New project」(新建项目)。
3. 填写:
   - **Name**: `everly`(或任意你喜欢的名字)
   - **Database Password**: 点「Generate a password」生成并**立即保存到你的密码管理器**——这个密码以后直连数据库时要用，丢了只能重置。
   - **Region**: 选 `Northeast Asia (Tokyo)` 或 `Southeast Asia (Singapore)`(离中国近、延迟低)。
   - **Plan**: Free 即可开始。
4. 点「Create new project」,等 1-2 分钟初始化完成。

**验证**:Dashboard 顶部显示项目名,左侧菜单完整出现(SQL Editor、Table Editor、Authentication 等都可见)。

---

## 第 2 步:配置邮箱验证(认证方式)

Everly 需要:邮箱+密码注册(带验证码确认)、邮箱验证码登录、密码重置。这些全部基于 Supabase 内置的认证邮件。

1. Dashboard 左侧「Authentication」→「Sign In / Up」(或「Providers」)。
2. 确保「Email」provider 是 **Enabled**(默认已启用)。
3. 同一页面找到「Confirm email」开关:
   - **开启它**(注册后需要点邮件里的确认链接/输入验证码)。
4. 左侧「Authentication」→「Email Templates」(邮件模板),检查 4 个模板(Confirm signup、Magic Link、Reset Password、Invite User):
   - 模板内容默认即可,中文提示可自行修改。
   - 模板里的 `{{ .ConfirmationURL }}` 和 `{{ .Token }}` 变量**不要删**:`{{ .Token }}` 就是客户端用的 6 位验证码。

> 注意:Free 套餐用 Supabase 内置邮件服务,每小时只能发 2 封邮件(有速率限制)。开发测试阶段够用;以后正式上线需要接自己的 SMTP(在 Authentication → SMTP 设置,推荐 Resend / 阿里云邮件推送等),这是后续的事。

5. 左侧「Authentication」→「URL Configuration」:
   - **Site URL**: 留默认(或填你以后的正式域名)。
   - **Redirect URLs**: 添加一条 `everly://auth-callback`(客户端深链,注册确认后从邮件拉回 App 用;iOS 上后续配 Associated Domains 时可换成 https 链接)。

**验证**:Authentication → Sign In / Up 页面 Email provider 显示 Enabled,Confirm email 已开启。

---

## 第 3 步:执行数据库迁移(核心)

SQL 文件在项目 `supabase/migrations/` 目录下。**按顺序**执行:

1. `202611210001_baseline.sql` — 表结构(资料、积分账本、订阅、商店、权益上限)
2. `202611210002_credit_rpc.sql` — 积分引擎(发放、预扣、结算、流水)
3. `202611210003_account_state.sql` — 订阅生命周期、结账、账户状态、注册赠送
4. `202611220001_account_uid.sql` — 为现有账户回填 UID，并为新账号从 1000000 起自动分配七位 UID

5. `202611220002_subscription_billing_interval.sql` — 返回当前订阅的月付或年付周期
6. `202611230001_daily_login_reward.sql` — 每日来信领积分和订阅续费时的有效期更新
7. `202611230002_profile_features.sql` — 账户成长、成就和普通公告
8. `202611240001_peach_coin_wallet.sql` — 桃心币钱包
9. `202611240002_peach_companions.sql` — 桃心币伴侣功能
10. `202611240003_operations_messages.sql` — 运营邮件收件名单、奖励领取和活动公告

已有环境只应用尚未执行的迁移。发布支持每日来信的 iOS 客户端前先应用第六条迁移。客户端需要查询领取资格，查询失败时会显示重试。

操作方法(每个文件一次):

1. 打开本地文件,全选复制内容。
2. Dashboard 左侧「SQL Editor」→「New query」。
3. 粘贴全部内容,点「Run」(或 Cmd+Enter)。
4. 看到「Success. No rows returned」即为成功。
5. 若报错:检查是否按顺序执行了前一个文件;报错信息截图发给 Claude。

**验证**:执行完迁移后,在 SQL Editor 里跑:

```sql
select code, display_name, monthly_grant_credits from everly_private.subscription_plans order by sort_order;
```

应返回 4 行:free(0)、base(200)、pro(500)、ultra(1200)。

再跑:

```sql
select product_code, unit, price_cny, credits from everly_private.store_catalog order by display_order;
```

应返回 10 行(3 档月订阅、3 档年订阅、4 个积分包)。

---

## 第 4 步:创建头像存储桶

1. Dashboard 左侧「Storage」→「New bucket」(新建存储桶)。
2. 名称填 `avatars`,勾选 **Public bucket**(公开桶,头像用公开 URL 访问),点 Create。
3. 创建后进入 `avatars` 桶 → 右上角「Policies」→「New policy」→ 选「For full customization」:
   - Policy name: `own avatar upload`
   - Allowed operation: 勾 **Select**、**Insert**、**Update**
   - Target column: 默认
   - USING expression:
     ```sql
     auth.uid()::text = (storage.foldername(name))[1]
     ```
   - WITH CHECK expression:
     ```sql
     auth.uid()::text = (storage.foldername(name))[1]
     ```
   - 保存。

这条策略的含义:每个登录用户只能读写 `avatars/<自己的用户ID>/` 路径下的文件(客户端按 `用户ID/avatar.jpg` 上传),互相无法覆盖头像。

**验证**:点进 avatars 桶,在 Policies 里能看到这条包含 auth.uid() 的策略。

---

## 第 5 步:部署 Edge Functions(4 个)

先装 Supabase CLI(终端里执行,只需一次):

```bash
brew install supabase/tap/supabase
```

然后在 Everly 项目根目录执行登录并关联项目:

```bash
cd /Users/jiangzhiwan/Desktop/Everly
supabase login
supabase link --project-ref <你的项目REF>
```

> 项目 REF 的位置:Dashboard「Project Settings」(设置,齿轮图标)→「General」→「Reference ID」,复制那串小写字母数字。

部署 4 个函数(每个部署一次即可):

```bash
supabase functions deploy ai-gateway
supabase functions deploy subscription-simulator
supabase functions deploy delete-account
supabase functions deploy uid-login
```

**验证**:Dashboard 左侧「Edge Functions」能看到 4 个函数,状态为绿色。

---

已有环境先应用第四条迁移，再部署 `uid-login`。发布支持 UID 的客户端前，用测试账户在云端账户页查看 UID，然后分别验证邮箱和 UID 密码登录。UID 登录在取得会话之前调用，`supabase/config.toml` 为该函数配置了 `verify_jwt = false`。函数通过 Supabase Auth 验证密码，UID 与邮箱的映射由服务端查询。

---

已有环境更新 AI 扣费时，先应用 202611240004_ai_credit_settlement.sql，再部署 ai-gateway。更新 iOS 后，用测试账号清除本地对话模型配置并发送一次文本消息。按默认计价，收到回复后余额减少 1 积分，流水出现一笔扣除。余额不足或云端配置缺失时，余额保持不变。

---

## 第 6 步:配置密钥(Edge Function Secrets)

在项目根目录执行(每个 set 一条命令):

```bash
supabase secrets set OPENAI_COMPATIBLE_BASE_URL=https://你的上游地址
supabase secrets set OPENAI_COMPATIBLE_KEY=你的上游API密钥
supabase secrets set OPENAI_COMPATIBLE_MODEL=对话模型名
supabase secrets set OPENAI_COMPATIBLE_IMAGE_MODEL=图片生成模型名
supabase secrets set ALLOW_SUBSCRIPTION_SIMULATION=true
```

说明:

| 密钥 | 说明 |
| --- | --- |
| `OPENAI_COMPATIBLE_BASE_URL` | 你的 OpenAI 兼容上游地址。例如 `https://api.openai.com`、`https://api.moonshot.cn/v1` 填 `https://api.moonshot.cn`、或任何兼容中转站。结尾不要带 `/`。 |
| `OPENAI_COMPATIBLE_KEY` | 该上游的 API Key,只存服务端,客户端永远拿不到。 |
| `OPENAI_COMPATIBLE_MODEL` | 默认对话模型名,如 `gpt-4o-mini`、`deepseek-chat` 等。客户端请求可以带 model 字段覆盖;不填时用这个默认值。 |
| `OPENAI_COMPATIBLE_VISION_MODEL` | 可选。图片理解模型名，未设置时使用默认对话模型，该模型需支持图片输入。 |
| `OPENAI_COMPATIBLE_IMAGE_MODEL` | 图片生成模型名。未设置时，生图请求会在预占积分前返回配置错误。 |
| `ALLOW_SUBSCRIPTION_SIMULATION` | 固定 `true`。模拟支付开启;以后接真实支付时改成 false 即关闭商店模拟结账。 |

**验证**:执行 `supabase secrets list`,确认所需密钥已设置。

---

## 第 7 步:快速端到端自测(可选但推荐)

1. Dashboard「Authentication」→「Users」→「Add user」→ 填一个测试邮箱和密码,勾「Auto Confirm」创建。
2. SQL Editor 跑:
   ```sql
   select p.nickname, g.remaining_amount, g.grant_type
   from public.profiles p
   left join everly_private.credit_grants g on g.user_id = p.id;
   ```
   应看到该用户昵称为邮箱前缀,且有一笔 `signup` 类型 **20 积分**的赠送(注册赠送触发器已工作)。
3. SQL Editor 跑:
   ```sql
   select public.get_my_account_state();
   ```
   如果直接跑会报「authentication_required」——这是正常的,说明 RLS 保护生效(必须登录用户经 RPC 调用)。端到端调用要等客户端接上后再测。

---

## 第 8 步:收集客户端所需的两个值

打开 Dashboard「Project Settings」→「API」,把这两个值发给 Claude:

1. **Project URL** — 形如 `https://xxxxxxxx.supabase.co`
2. **anon public key** — 一长串 `eyJ...` 开头的字符串

> 这两个值是公开的(客户端可见),设计上就是给 App 用的,不算泄露密钥。真正敏感的 `service_role` key 和数据库密码**不要**发给任何人,也不要写进客户端。

发完这两个值,告诉我「配置完成」,客户端实现就开始。

---

## 附:日常管理速查

| 想做什么 | 在哪做 |
| --- | --- |
| 调整订阅/积分包价格 | Table Editor → `everly_private.store_catalog`,直接改 `price_cny` / `credits` |
| 调整各档角色/会话上限 | Table Editor → `everly_private.tier_limits` |
| 调整 AI 按次扣费单价 | Table Editor → `everly_private.ai_pricing`(chat/vision/image) |
| 调整订阅每月赠积分数 | Table Editor → `everly_private.subscription_plans` 的 `monthly_grant_credits` |
| 改注册赠送额度 | 注册赠送写死在触发器里为 20 积分;要改的话告诉 Claude 新数值,出一条小迁移执行即可 |
| 查某用户积分流水 | SQL Editor: `select * from everly_private.credit_ledger where user_id = '...' order by created_at desc;` |
| 查订单/结账记录 | `select * from everly_private.subscription_events order by created_at desc;` |
| 换上游供应商 | 重新执行第 6 步对应的 secrets set 命令即可,函数无需重新部署 |
| 关闭模拟支付 | `supabase secrets set ALLOW_SUBSCRIPTION_SIMULATION=false` |

## 附:数据结构总览(便于排查)

- `public.profiles` — 用户资料(昵称/头像/称呼/节奏/兴趣),客户端经 RLS 读写自己的行
- `everly_private.credit_grants` — 积分发放(注册/订阅/购买),带过期时间与幂等引用
- `everly_private.credit_reservations` — 每次请求的预扣记录(防并发超扣)
- `everly_private.credit_ledger` — 全量流水(发放/扣费/过期/退款)
- `everly_private.ai_requests` — 每次 AI 调用(幂等键、状态、扣费额)
- `everly_private.subscription_plans` — 4 档订阅定义(free/base/pro/ultra)
- `everly_private.user_subscriptions` — 每用户当前订阅(周期、续订、降级计划)
- `everly_private.store_catalog` — 商店商品(订阅月/年 + 积分包)
- `everly_private.tier_limits` — 各档功能上限(角色数、会话数、大文件解析、自主互动次数)
- `everly_private.feature_usage_daily` — 每日功能用量(自主互动/大文件解析)
- `everly_private.ai_pricing` — AI 按次单价(chat 1 / vision 2 / image 10)

### 「我的」页

按迁移顺序应用 `202611230002_profile_features.sql` 后，App 可读取账户成长与全员公告。Admin Console 的「公告管理」通过现有服务凭据保存、发布及撤下公告。可在测试数据库运行 `supabase/tests/profile_features.sql` 检查账户隔离、积分入账、经验上限与公告可见性。

### 桃心币、送礼与约会剧情

先在测试项目按顺序应用 `202611240001_peach_coin_wallet.sql` 和 `202611240002_peach_companions.sql`，再部署更新后的 `subscription-simulator`。第一条迁移停用旧四档积分包，数据库中的积分发放和流水可继续查询及使用。

测试项目将 `ALLOW_SUBSCRIPTION_SIMULATION` 设为 true 后，使用两个测试账号和同账号下两位恋人验收充值、兑换、赠礼与剧情。可在测试数据库运行 `supabase/tests/peach_coin_wallet.sql` 检查重复提交、跨账户隔离和三种解锁途径。桃心币余额、送礼流水与剧情权益保存在云账户内。恢复备份后，使用同一账号和原角色 ID 读取剧情权益。


## 站内邮件与活动公告

应用 `202611240003_operations_messages.sql` 后，macOS 运维台的「邮件与公告」可发布运营消息。邮件的定向名单在同一数据库事务中生成，奖励领取沿用积分与桃心币账本。活动「今日不再弹出」以服务器北京时间和账号为准。

可在测试库运行 `supabase/tests/operations_messages.sql`，检查发信权限、收件范围、双奖励重复领取、活动时间窗与跨日恢复。该 SQL 回滚测试写入。
