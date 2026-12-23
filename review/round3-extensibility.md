# PersonalDataWipe 第 3 轮 · 可扩展性审阅（只读）

> 审阅对象：`/workspace/PersonalDataWipe-c8zpbe4u`，基线 `main` / `0c628f5`，版本 `v2.3.0`（确认页与计划枚举刚落地）。
> 审阅方式：**纯静态阅读**。未执行 `PersonalDataWipe.ps1`，未跑 Pester/CI，未做任何删除/清理，未联网、未安装依赖、未修改任何代码/测试/README/VERSION。
> 审阅角度：下一版**最值得做什么、不值得做什么**，以及确认页之后“选择粒度、场景档、结果闭环、体检、覆盖缺口、边界”的产品边界。缺陷复现不在此文范围。
> 前置阅读：`round1-extensibility.md`、`round2-extensibility.md`、当前 `README.md`、`PersonalDataWipe.ps1`、`VERSION`、`tests/*.ps1`、`.github/workflows/ci.yml`。
> 报告时间：2026-12-23。

---

## 1. 结论先行

1. **v2.3.0 只完成了“可见性第一层”**：用户现在能看到“有哪些路径会被处理”，但仍不知道“这条路径是不是整目录删除、会连带删掉哪些用户可感知的内容、属于哪个目标组、风险多大”。下一层不是“更多选择”，而是**把确认页从“路径清单”升级为“影响清单”**，并让计划与执行可对账、执行结果可审计。
2. **目标组/子步骤选择与“保持整目录删除”并不天然冲突，但必须分三层看**：
   - **L1 视图分组**（只分组展示，不改变删除）：不冲突，现在就能做；
   - **L2 独立目标块选择**（如 `M07.Chrome`、`M15.SSH`、`M19.Containers`、`M20.8`）：概念上不冲突，因为每个块本身仍是整目录/独立目标；真正的冲突在工程层——当前模块函数硬编码目标、计划目录只是“描述”，选择无法直接流入执行；
   - **L3 目录内文件级选择**（保留 Chrome `Bookmarks`、`.ssh/config`、Office `Licensing`）：**直接冲突**，属于部分删除，vNext 明确不做。
3. **vNext 最值得做的是四项“不改删除范围”的能力**：确认页 2.0（删除单位 + 分组 + 敏感内容/风险 + 交互式真实路径 + “未列出也会删”）、计划与执行对账、逐目标结构化结果、Doctor 最小体检。四项共同解决“看得见但看不懂、看完仍不敢按、按完不知道结果”。
4. **场景档在模块级粒度下只能表达“删哪些模块”，不能表达“保留什么”**。“换机前”“共用电脑”如果承诺保留书签/私钥/Office 激活，就是假承诺；vNext 不做场景档，最多做**仅 `-DryRun` 可用**的 1–2 个“全清/浏览器全清”模板。
5. **结构化结果值得做，失败重试要拆开**：逐目标结果是 P1（审计与核对的基础）；`-RetryFailed` 是 P2，且只能在“只读 `TargetId`、不信任报告中的路径、PlanHash/Scope 校验、fail-closed”前提下做。对当前工具体量，整模块重跑已足够，重试的收益低于输入可信性风险。
6. **Doctor 最小集 8 项，并入 `-DryRun` 的 Preflight 小节**：不新增执行路径、不自动修复、不自动提权、不碰 Defender/执行策略。
7. **Prefetch / Timeline / InputPersonalization 明确不进 vNext**。前两者偏取证痕迹、收益低且争议大；InputPersonalization 只能在目标组模型之后作为“默认关闭的可选组”再评估。
8. **边界保持：单文件、离线、零遥测、默认仅当前用户、不绕过安全机制**。建议把 README 的口头约束升级为 CI AST 静态断言，并新增“危险参数默认 false、无 URL、无外部模块、无 RunAs、无服务/计划任务创建、结果重试只读 ID”等断言。

**一句话给下一版**：v2.3.0 让用户“看见会删什么”；vNext 要让用户“看懂这意味着什么、确认自己看到的就是会执行的、执行后能核对每一项”，而不是急着开放更细的删除选择。

---

## 2. 基线核对：确认页落地后还缺什么

### 2.1 已落地与残留缺口

| 第 2 轮建议 / 预期 | v2.3.0 状态 | 证据 | 本轮关注的残留缺口 |
|---|---|---|---|
| 确认页逐项列出删除内容 | **完成** | `Show-WipeConfirmationPreview` 在 Y/N 前打印 [PersonalDataWipe.ps1](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2218-L2230)；主流程调用 [L4358-L4370](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L4358-L4370) | 只列“路径/类型/大小”，没有“删除单位/目标组/风险/包含什么” |
| 计划枚举与 DryRun 共用 | **部分完成，口径需修正** | 计划目录 `$script:WipePlanCatalog` [L1199-L1594](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1199-L1594)；DryRun 实际由模块函数执行并 `Add-DryRunTarget` [L4401-L4438](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L4401-L4438)、[L1123-L1145](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1123-L1145) | **两套枚举**：计划是静态目录，执行是模块函数；动态条目/按盘枚举会不一致；README“共用同一份目标目录”表述过强 [README.md](file:///workspace/PersonalDataWipe-c8zpbe4u/README.md#L141-L143) |
| M07 / M15 / M19 展开 | **完成** | M07/M19 走 `$expandModules` [L2021](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2021)；M15 以 `Kind='children'` 展开 [L1379-L1381](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1379-L1381) | **最危险的 M20 没有展开**；M20 含 Office 激活、DPAPI、事件日志 [L1560-L1590](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1560-L1590) |
| `-PreviewLimit` / `-FullPreview` | **完成** | 参数 [L137-L138](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L137-L138)；渲染 [L2149-L2215](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2149-L2215) | 默认交互式显示**脱敏路径**，与“核对真实路径”目标冲突 |
| 目标组 / 子步骤模型 | **未做** | `Group`/`Risk`/`TargetId`/`Applicability` 全文 0 命中 | `Stage` 字段已存在但**从未渲染**，是最便宜的“组”来源 |
| 内置场景档 | **未做** | 无 `-Profile` / `-Preset` | 模块级粒度下无法表达“保留什么” |
| 结构化结果 + 失败重试 | **未做** | 真实运行只有模块级统计与错误表 [L780-L795](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L780-L795)；DryRun 报告只有 5 字段 [L660-L755](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L660-L755) | 无逐目标结果、无 `Retryable`、无 `TargetId` |
| `-Doctor` 并入 DryRun | **未做** | `Doctor` 0 命中 | 无环境预检 |
| 进程未退出时 fail-closed | **未完成** | `Stop-ProcessAndWait` 超时返回 `$false` 并记错误 [L2325-L2336](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2325-L2336)，但调用点普遍 `\| Out-Null` 丢弃返回值（如 M07 [L2921](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2921)） | 进程未退出仍继续删，产生半删除状态；这是“结果可信/可重试”的前置缺陷 |
| 覆盖缺口 | **未做** | `Prefetch`/`Timeline`/`InputPersonalization` 0 命中 | 需要明确“不做”而不是继续留在“下一批” |

### 2.2 本轮自行核对的关键事实

| 校验项 | 结论 | 证据 |
|---|---|---|
| 计划目录规模 | 21 个模块、约 **352 条**静态条目（本次静态计数） | [L1199-L1594](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1199-L1594) |
| 计划是否带 `Stage` | **带**，但确认页与报告都不显示 | 条目含 `Stage`，`Format-WipePlanTargetLine` 只输出标记/类型/路径/大小 [L2107-L2127](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2107-L2127) |
| 计划是否带风险级 | **没有** | `Risk` 全文 0 命中 |
| 计划是否带目标组 ID | **没有**；只有自由文本 `Stage`（如 `M19 Cloud`、`M20.2 Office`） | [L1485-L1590](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1485-L1590) |
| 计划与执行是否同一枚举 | **否**。计划读静态目录；DryRun 通过模块函数实际调用 `Remove-PathSafe` 记录 | 计划 [L2014-L2057](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2014-L2057)；执行 [L4401-L4438](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L4401-L4438) |
| 动态目标的预览状态是否准确 | **不准确**。`HKU\S-1-5-21-*` 在未开 `-AllUsers` 时执行会 `scope-excluded`，预览却按 `dynamic` 直接记为 `[PLAN]` | 目录 [L1577](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1577)；预览 dynamic 分支 [L1911-L1914](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1911-L1914)；执行作用域 [L1002-L1019](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1002-L1019) |
| M02 预览与执行计数是否一致 | **不一致**。预览固定 1 条“动态”；执行按盘符/回收站 SID 逐项记录 | 目录 [L1208](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1208)；执行 [L2714-L2765](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2714-L2765) |
| 真实运行是否有逐目标结果 | **没有**。只有 `$script:Stats` 与 `$script:ModuleStats` | [L4417-L4427](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L4417-L4427) |
| 是否存在 `-RetryFailed` / `-Doctor` / `-Preset` | **都没有** | 全文 0 命中 |
| 是否有网络调用 | **没有**，且已有静态断言 | [tests/PersonalDataWipe.Tests.ps1](file:///workspace/PersonalDataWipe-c8zpbe4u/tests/PersonalDataWipe.Tests.ps1#L445-L447) |
| 是否默认仅当前用户 | **是**，危险开关默认 false | 选项构造 [L171-L188](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L171-L188)；作用域根 [L1048-L1096](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1048-L1096) |

---

## 3. 逐项评估

**成本口径**：`S` = 单文件内局部改动，不触及执行流；`M` = 触及 1–2 处结构（预览/报告/选择器/摘要）；`L` = 多处重构 + 文档与测试同步；`XL` = 架构级变更，需先立项。
**风险口径**：`低` = 只影响展示/只读；`中` = 影响执行顺序、报告口径或部分删除面；`高` = 可能改变“删哪些路径”或产生不可逆数据丢失。
**冲突口径**：指与“单 `.ps1`、免安装、零依赖、零网络、个人自用、默认当前用户”的定位冲突。

### 3.1 下一层最值得做什么：从“路径清单”到“影响清单”

#### 现状：确认页解决了“看得见”，但没解决“看得懂”

v2.3.0 的确认页已经能做到：

- 按模块分组；
- 列出路径/类型/大小/顶层条目数；
- 展开 M07/M15/M19 的顶层内容；
- 用 `[PLAN]/[LINK]/[SCOPE]/[PROTECT]/[ADMIN]/[MISSING]/[ERROR]` 标记状态；
- 用 `-PreviewLimit` 控制行数、`-FullPreview` 展开并显示原始路径。

但用户在 Y/N 前真正需要回答的四个问题，现在仍答不出来：

| 问题 | 当前确认页 | 用户实际需要 |
|---|---|---|
| 这条目标是不是“整目录删除”？列出的子项是不是全部？ | 只显示“目录 + 顶层 N 项”，再显示“其余 N 项”；**没有说明“未列出的也会删”** | 明确 `整目录（含未列出的 N 项）` / `逐项删除（父目录保留）` / `单文件` / `注册表键` |
| 这条路径里有什么用户可感知的内容？ | 只显示路径名；`User Data`、`.ssh`、`.android` 对普通用户不可解释 | `含书签/密码/Cookie/扩展`、`含 SSH 私钥/known_hosts/authorized_keys`、`含 Android 签名 keystore`、`含 Office 激活` |
| 这些目标属于哪个“目标组”？ | `Stage` 字段存在但**完全不显示** | 显示 `M19 Cloud / M19 VM / M19 Android`、`M20.2 Office / M20.8 EventLogs` |
| 我看到的是不是实际会执行的？ | 计划是静态目录，执行是模块函数；动态目标会不一致 | 明确“计划快照”与“实际枚举”的差异，并给出对账 |

#### 具体证据

1. **删除单位不明**：M07 的 `Kind='path'` 表示整个 `User Data` 删除 [L1260-L1266](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1260-L1266)，实际 `Remove-PathSafe` 整目录 [L2908-L2923](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2908-L2923)；预览只显示“目录 + 顶层 N 项” [L2118-L2120](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2118-L2120) 与“其余 N 项” [L2199-L2201](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2199-L2201)。用户很容易理解成“只删列出来的这些”。
2. **M15 的语义相反**：`.ssh` 是 `Kind='children'`，实际逐个删除子项、父目录保留 [L3103-L3111](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L3103-L3111)。预览里每个子项是独立 `[PLAN]` 行，但页面没有说明“父目录保留、逐项删除”。
3. **目标组完全不可见**：M19 有约 70 条条目，`Stage` 已经天然分成 `Cloud/VM/Android/Maven/Cargo/...` [L1485-L1590](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1485-L1590)；M20 有 `M20.1–M20.8` 的天然分组 [L1560-L1590](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1560-L1590)。但渲染函数没有输出 `Stage` [L2107-L2127](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2107-L2127)，报告也没有 `Group` 字段 [L660-L755](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L660-L755)。
4. **最危险的 M20 没有展开**：`$expandModules = @('M07', 'M19')` [L2021](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2021)。M20 的 `OneDrive`、`Office\Licensing`、`Ngc` 等整目录只显示目录名与顶层条目数，不显示里面的内容；而 M20 恰好包含 Office 激活丢失、DPAPI 不可逆、事件日志机器级影响 [README.md](file:///workspace/PersonalDataWipe-c8zpbe4u/README.md#L526-L532)。
5. **脱敏默认削弱了“可核对”**：交互式确认页默认显示 `%USERPROFILE%`，而不是真实路径 [L2112](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2112)、[L2164-L2168](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2164-L2168)。在多账户、junction、重定向 profile 的机器上，用户无法确认“这个 `%USERPROFILE%` 到底是哪个账户”。`-FullPreview` 可以显示原始路径，但需要用户预先知道并主动加；`-Yes` / `-NonInteractive` 更是只显示按模块汇总 [L4361-L4364](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L4361-L4364)。
6. **计划与 DryRun 不是同一份枚举**：README 说“与 `-DryRun` 共用同一份目标目录” [README.md](file:///workspace/PersonalDataWipe-c8zpbe4u/README.md#L143)，但 DryRun 实际是执行 21 个模块函数、由 `Remove-PathSafe` 等记录目标 [L4401-L4438](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L4401-L4438)、[L1123-L1145](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1123-L1145)。Pester 只做**源码级静态一致性**，无法覆盖动态差异：`HKU\S-1-5-21-*` 在预览里是 `[PLAN]`，执行时会因未开 `-AllUsers` 变成 `scope-excluded` [L1577](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1577)、[L1911-L1914](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1911-L1914)、[L1002-L1019](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1002-L1019)；M02 预览固定 1 条，执行按盘符/回收站 SID 多条 [L1208](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1208)、[L2714-L2765](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2714-L2765)。

#### 建议的“确认页 2.0”信息模型

不需要改删除逻辑，只需在计划条目上增加**展示元数据**，并在渲染层输出：

| 字段 | 取值 | 来源 | 产品作用 |
|---|---|---|---|
| `DeletionUnit` | `整目录` / `逐项删除（父目录保留）` / `单文件` / `注册表键` / `服务` / `命令` | 由 `Kind` 推导：`path`+目录 = 整目录；`children` = 逐项；`path`+文件 = 单文件；`registry` = 注册表键 | 回答“列出的子项是不是全部” |
| `Group` | 直接复用 `Stage`，规范成 `M19 Cloud`、`M20.8 EventLogs` 等 | 目录已有 `Stage` | 回答“属于哪个目标组”，为未来组选择铺路 |
| `Risk` | `低/中/高/不可逆` | 静态表，按模块/目标组维护 | 让用户一眼看到 M20.2 Office、M20.7 DPAPI、M19 Android 等高风险项 |
| `Contains` | 已知敏感内容的短标签，如 `书签/密码/Cookie/扩展`、`SSH 私钥/known_hosts`、`Android keystore`、`Office 激活` | 静态表，只对已知目录 | 把“路径名”翻译成“用户能感知的损失” |
| `AllChildren` | `整目录：未列出的 N 项也会删除` | 由目录枚举数计算 | 消除“只删显示项”的误解 |

**关键约束**：

- `Contains` 是**解释性标签**，不是删除清单；不得因为标签而改变删除范围。
- 标签必须可测试：每个标签只能出现在对应的模块/目标组；未知目录不得猜测。
- 标签文案必须保守。例如 `.ssh` 写“含私钥/known_hosts/config”，不能写“可能含私钥”；M20 Office 写“会丢失激活”，不能写“可能影响”。

#### 目标组/子步骤选择与“整目录删除”的冲突分析

| 层级 | 例子 | 与“整目录删除”的关系 | 工程可行性 | 建议 |
|---|---|---|---|---|
| **L1 视图分组** | 确认页按 `M19 Cloud / VM / Android`、`M20.1–M20.8` 分组展示 | **不冲突**：只改变展示，不改变删除 | 高：`Stage` 已存在，渲染即可 | **vNext 做** |
| **L2 独立目标块选择** | `-Exclude M07.Chrome`、`-Modules M15.SSH`、`-Exclude M19.Containers`、`-Exclude M20.8` | **概念不冲突**：每个块本身是独立目录/独立目标，仍是整目录删除 | 中低：模块函数硬编码目标数组，计划目录不参与执行；要支持选择必须改模块函数或统一执行模型 | **P2，先立项 X1** |
| **L3 目录内文件级选择** | 只删 Chrome `Login Data` 保留 `Bookmarks`；只删 `.ssh/id_rsa` 保留 `config/authorized_keys`；保留 Office `Licensing` | **直接冲突**：属于部分删除，且浏览器/profile 一致性、同步回写、应用重建风险高 | 低：需要真机验证与文件级白名单 | **明确不做** |

**结论**：

- “目标组选择”本身不违背“整目录删除”，但它违背当前**双轨枚举**的工程现实：确认页读静态目录，执行读模块函数，二者只靠 Pester 源码比对防漂移 [tests/PersonalDataWipe.Plan.Tests.ps1](file:///workspace/PersonalDataWipe-c8zpbe4u/tests/PersonalDataWipe.Plan.Tests.ps1#L444-L535)。在选择能力落地前，必须先决定“执行是否由目录驱动”（X1）。
- “子步骤选择”如果指“在同一个目录里保留某些文件”，就是部分删除，vNext 不应提供；如果指“选择某个独立目标块”，那是 L2，不是 L3。

#### 在不改删除范围的前提下，如何提供“子步骤可见性/选择”

建议把“看”和“删”彻底分开：

1. **可见性（vNext，P1）**：`Stage` → `Group`，`Kind` → `DeletionUnit`，静态 `Risk`/`Contains`，整目录“未列出也会删”提示，M20 也展开。全部只读。
2. **视图选择（vNext，P1 可选）**：新增 `-PreviewGroup <id>` 仅与 `-DryRun` 组合，用于“只看 M19 Cloud”或“只看 M20.8”，并在页首大字标注“**仅筛选显示，不改变删除范围**”；与真实执行组合时直接退出码 4。这样既满足“想聚焦看”的需求，又不会让用户误以为排除了。
3. **执行选择（P2，需 X1）**：只有当模块函数开始消费“选中目标组”后才提供 `-ExcludeGroup`；每个组必须是**独立目标块**，不得是目录内文件子集；`-Modules M07` 仍等于全部组，保持向后兼容。
4. **不做的事**：不提供“在确认页里勾选某个文件不删”的交互；不提供 `-KeepBookmarks` / `-KeepSshConfig` / `-KeepOfficeLicense` 这类看似贴心、实则部分删除的开关。

**验收标准（P1-1）**：

- 每个目录目标行都显示 `整目录` 或 `逐项删除（父目录保留）`；
- 整目录目标行显示“未列出的 N 项也会删除”；
- M19/M20 条目显示 `Group`（复用 `Stage`），且可按组汇总；
- M20 至少展开 `OneDrive`、`Office\Licensing`、`Ngc` 三个高风险目录的顶层内容；
- 交互式默认显示真实路径；`-FullPreview` 仍可强制；日志/报告仍默认脱敏；
- 以上全部只读，`Remove-PathSafe` 调用次数与 v2.3.0 完全一致。

---

### 3.2 场景档：边界、默认值、风险提示

#### 先定义边界

场景档（Preset）只能是**选择简写**，不能是执行模式，也不能是“保留承诺”。它只能引用内置模块/目标组，不能接收自定义路径、命令或脚本。

在 v2.3.0 的模块级粒度下，场景档只能表达“删哪些模块”，**不能表达“保留什么”**。因此：

| 场景档 | 能否在模块级安全表达 | 边界与默认值 | 风险提示 | 结论 |
|---|---|---|---|---|
| **换机前** | **否**。用户通常想保留书签、SSH 私钥、Office 激活、聊天记录；但 M07/M15/M20 都是整块删除，无法“只清登录态、保留书签/私钥/激活” | 若强行做，只能整块排除 M07/M15/M20，导致凭证残留，或整块删除导致资料丢失 | **假承诺**：档名暗示“保留资料”，实际无法保证 | **vNext 不做**；等 L2 组选择后再评估 |
| **共用电脑** | **否**。默认仅当前用户是对的；但 M20.8 事件日志是机器级、M20 DPAPI/凭据是当前用户，模块级无法只清“我的账户”而不影响审计/其他用户 | 若做，必须排除整个 M20，凭证又清不干净；若包含 M20，事件日志影响所有用户 | 影响他人、审计冲突、责任面扩大 | **vNext 不做**；共享机场景继续建议“重置此电脑/重装” |
| **只清浏览器** | **可以，但名字会误导**。它等于 `-Modules M07`，会删除整个 `User Data`（含书签、密码、Cookie、扩展），不是“只清登录态” | 若做，档名必须是 `browser-full`，不是 `只清浏览器`；默认 DryRun；必须提示“书签/密码/扩展都会丢失” | 用户以为只清登录态，实际丢书签/密码 | **最多做 DryRun-only 模板**，不作为 vNext 主卖点 |

#### 如果一定要做场景档：最小安全规则

1. **只允许 `-DryRun`**：`-Preset <name>` 单独出现时只生成计划并以退出码 0 结束；与真实执行组合一律退出码 4，提示“先用 -DryRun 核对”。这样场景档永远不会变成“一键删除”。
2. **不得隐式扩大作用域**：任何档都不得自动启用 `-AllUsers`、`-IncludeOtherDrives`、`-IncludeRemovable`、`-SystemWide`、`-SecureErase`、`-IncludeVss`。
3. **不得隐式跳过确认**：档不得与 `-Yes` / `-NonInteractive` 组合；未来若要允许真实执行，必须交互式展开完整预览，并要求用户输入档名确认。
4. **必须打印“删什么/不删什么/不可逆什么/不适合谁”**：尤其是 M07 书签/密码、M15 私钥、M19 Android keystore、M20 Office 激活/事件日志。
5. **未知档退出码 4**；`-Preset` 与 `-Modules` 同时出现时拒绝（避免“档 + 手选”歧义）；`-Exclude` 是否允许在档上做减法，建议 vNext 不允许，保持简单。
6. **档名不得承诺保留**：`sell-all`、`browser-full`、`credentials-only` 可以；`handover-keep-data`、`keep-bookmarks` 不可以。

#### 是否应默认只读预览

**是，场景档应默认只读。** 理由：

- 场景档的价值是“少背参数”，不是“少确认”；它越方便，越容易在没看清的情况下执行。
- 当前确认页对 `-Yes` 只打印按模块汇总 [L4361-L4364](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L4361-L4364)，如果场景档再默认跳过交互，用户实际看到的信息比手动选模块更少。
- “更可停止、更诚实”的产品主线要求：**越自动化的入口，越要强制预览**。

**建议**：vNext 不做场景档；如果产品坚持，只做 `-Preset sell-all -DryRun` 与 `-Preset browser-full -DryRun` 两个只读模板，且不进入真实执行路径。

---

### 3.3 结构化结果 + 失败目标重试：契约、幂等、日志/退出码

#### 是否值得做：拆成两件事

| 能力 | 用户价值 | 成本 | 风险 | 结论 |
|---|---|---|---|---|
| **逐目标结构化结果** | 高：执行后能核对“每个目标是成功/失败/跳过/被阻塞”；支持“先 DryRun 计划、再执行、再对比”；支持用户把摘要附到 Issue 前自查 | `M–L`：需要让删除原语记录逐目标结果，扩展 summary schema | 中：报告含路径（隐私）；逐目标记录会增加内存/IO；状态词表要统一 | **P1，值得做** |
| **失败目标重试 `-RetryFailed`** | 中：文件被占用时不用整轮重跑；但当前工具单机单次运行，整模块重跑的代价并不高 | `M`：解析报告、重新枚举、ID 匹配、作用域校验、退出码 | 中–高：报告是外部输入，可能被篡改；目标漂移；重试可能放大误删 | **P2，条件做**；先有 P1 结果与 fail-closed |

#### 建议的结果契约（schema v2）

顶层：

```json
{
  "Tool": "PersonalDataWipe",
  "SchemaVersion": 2,
  "RunId": "20261223-153000-ab12",
  "ParentRunId": null,
  "Version": "2.3.0",
  "Mode": "real | dry-run | test-mode | dry-run+test-mode",
  "StartedAt": "...",
  "EndedAt": "...",
  "ExitCode": 0,
  "Scope": { "AllUsers": false, "IncludeOtherDrives": false, "IncludeRemovable": false,
             "SystemWide": false, "SecureErase": false, "IncludeVss": false,
             "Administrator": true },
  "Selection": { "Modules": ["M01"], "Excluded": [], "Preset": null, "PlanHash": "..." },
  "Summary": { "Total": 0, "Deleted": 0, "Failed": 0, "Blocked": 0, "NotFound": 0,
               "Skipped": 0, "ScopeExcluded": 0, "RequiresAdmin": 0, "Protected": 0 },
  "Modules": [ { "Id": "M07", "Name": "...", "Deleted": 0, "Failed": 0, "Skipped": 0, "Seconds": 0.0 } ],
  "Targets": [ {
      "TargetId": "M07:Edge:9f2c1a7b3d40",
      "Module": "M07", "Group": "M07 Edge", "Action": "DeletePath", "Kind": "path",
      "Status": "deleted | failed | blocked | not-found | skipped | scope-excluded | requires-admin | protected",
      "ErrorCategory": "in-use | access-denied | not-found | path-invalid | service-failed | appx-failed | wsl-failed | command-failed | process-not-exited | unknown",
      "Retryable": false, "Attempts": 1, "DurationMs": 12, "SizeBytes": 0,
      "Detail": "脱敏后的说明"
  } ],
  "Warnings": [],
  "Errors": []
}
```

约束：

- `TargetId` 必须是**稳定、可重算**的：`Module + Group + Action + 规范化路径` 的哈希（取前 12–16 位）。报告展示路径，但重试只信 `TargetId`。
- `Status` 与 `Mode` 绑定：DryRun 继续使用 `would-delete`（不破坏现有报告消费者），真实运行使用 `deleted/failed/blocked/not-found`；文档写清词表。
- `Retryable` 只在真实运行有意义；DryRun 固定 `false`。
- `Detail` 继续脱敏；默认不写凭据值、不写命令输出原文。
- 旧字段 `Module/Target/Action/Status/Detail` 保留，避免破坏现有脚本；新增字段只做增量。

#### 幂等性契约

| Action | 重复执行的结果 | 是否算失败 | 可否重试 |
|---|---|---|---|
| `DeletePath` / `DeleteLink` | 路径不存在 → `not-found`，视为“已满足” | 否 | 否（已满足） |
| `DeleteRegistryKey` | 键不存在 → `not-found`，视为“已满足” | 否 | 否 |
| `DeletePathWildcard` | 无匹配 → `not-found` / `no-match`，视为“已满足” | 否 | 否 |
| `StopService` / 恢复 | 已停止再停 → 成功；恢复失败 → `service-failed` | 恢复失败算失败 | 可（`service-failed`） |
| `ClearEventLog` | 再次清空成功，但会再写 1102/104 事件 | 否（数据层面幂等，日志层面不幂等） | 否 |
| `ResetAppx` | 包状态已变化，重注册/再删除可能失败 | 算失败 | **否**（状态不可假设） |
| `DeleteWslPath` / `ClearWslGitConfig` | 不存在/已清空 → 成功或 `not-found` | 否 | 否 |
| `SecureErase` / `DeleteShadowCopies` | 不按目标记录，不属于重试范围 | 失败算失败 | **否**（代价高、影响面大） |
| 进程终止 | 不是删除目标；进程未退出会导致后续目标 `blocked` | `blocked` 算失败 | 可（`process-not-exited`） |

**前置缺陷**：`Stop-ProcessAndWait` 超时返回 `$false` 并记录错误 [L2325-L2336](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2325-L2336)，但 M07 等调用点 `| Out-Null` [L2921](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L2921)。这意味着“进程未退出”只会计入失败，却**不会阻止后续删除**，产生半删除状态。要让“结果可信/可重试”，必须先把这个返回值接住：返回 `$false` 时把相关目标标记 `blocked` 并跳过删除（fail-closed）。

#### `-RetryFailed` 的安全契约

如果 P2 做重试，必须满足：

1. **只读 ID，不读路径**：从报告中只取 `SchemaVersion/RunId/PlanHash/Scope/Targets[].TargetId/Status/Retryable`；绝不把报告中的 `Target`/`Detail` 传给 `Remove-PathSafe`。
2. **重新枚举、ID 匹配**：按当前作用域与模块重新生成计划，计算 `TargetId`，只重试 `failed/blocked + Retryable=true` 且 ID 能匹配上的目标；匹配不到 → 跳过并 `Warnings`，不计失败。
3. **作用域/版本校验**：`PlanHash`、`Scope` 或 `Version` 与当前运行不一致 → 退出码 4（不做 `-ForceRetry` 后门，避免跨版本语义变化导致误删）。
4. **上限与取消**：`-MaxRetryTargets`（默认 200）；`-NonInteractive` 必须配合 `-Yes`；Ctrl+C 按取消（退出码 3）。
5. **不自动提权、不自动改作用域**：重试沿用本次命令行作用域；报告里的 `AllUsers=true` 不得自动开启。
6. **只写新报告**：生成 `*.retry.summary.json`，带 `ParentRunId`，不修改原报告；不建长期 journal，不跨重启续跑。
7. **退出码不变**：`0` = 全部重试目标成功/已满足；`2` = 仍有 `failed/blocked`；`3` = 取消；`4` = 报告无效/哈希不匹配/作用域不一致。无重试目标时返回 `0` 并打印“没有可重试目标”，不要用 `2` 伪装失败。
8. **报告即隐私**：重试报告默认脱敏；若允许 `-FullReport`，首行警告并禁止上传；重试只读 ID，因此脱敏报告也能工作。

#### 日志与退出码

- **控制台**：结束时打印按状态汇总 + 最多 10 条失败目标（脱敏）+ 报告路径；不再只打印模块级统计。
- **`*.summary.json`**：始终写（日志目录可写时），包含逐目标结果；`-DryRun` 报告与真实运行报告共用 schema，仅 `Mode` 不同。
- **transcript**：仍默认关闭；`-Transcript` 只作为完整控制台记录，不作为结果真相源。
- **退出码**：保持 `0/2/3/4`；`blocked` 计入失败（2）；`not-found` 不计失败；`scope-excluded`/`requires-admin`/`protected` 不计失败；`requires-admin` 在真实模式下通常会先以 4 中止。
- **性能**：逐目标记录会增加内存；用 `-MaxReportTargets` 同样的截断策略，报告写 `Truncated/Omitted`，汇总仍按全量。

**结论**：P1 做“逐目标结果”，P2 再做“重试”。不要在 vNext 同时引入结果 schema + 重试文件解析，否则一旦 schema 或 fail-closed 有偏差，重试会放大错误。

---

### 3.4 `-Doctor` 执行前体检的最小集合

#### 原则

- **只读**：不修改执行策略、不解除 MOTW、不关 Defender、不改服务、不自动提权、不自动修复。
- **不新增执行路径**：`-Doctor` 只是 `-DryRun` 的只读别名，或 `-DryRun` 报告中的 `Preflight` 小节；不产生第二条主流程。
- **输出可操作建议**：每项 `blocking / non-blocking` + “用户可自行处理”的一句话；不替用户做。
- **隐私**：体检结果含 OS build、服务状态、路径可写性；报告首尾保留“含个人数据位置，请勿外发”。

#### 最小 8 项

| # | 检查 | 方法 | 阻断性 | 用户建议 | 备注 |
|---|---|---|---|---|---|
| 1 | PowerShell 版本/edition | `$PSVersionTable.PSVersion` / `PSEdition` | 非阻断 | PS7 下 `PasswordVault` 不可用，M20.6 会跳过；建议 5.1 执行 M20 | 与现有 README 已知限制一致 [README.md](file:///workspace/PersonalDataWipe-c8zpbe4u/README.md#L552-L557) |
| 2 | 管理员权限 | `Test-IsAdministrator` | 真实模式阻断；DryRun 非阻断 | 右键“以管理员身份运行” | 真实模式已在主流程校验 [L4238-L4247](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L4238-L4247) |
| 3 | 执行策略 / MOTW | `Get-ExecutionPolicy -List`；`Get-Item -Stream Zone.Identifier` | 非阻断（能运行到这里通常已解决） | 仅提示，不自动 `Set-ExecutionPolicy`/`Unblock-File` | 保持“不绕过安全机制” |
| 4 | 日志/报告目录可写 | 复用 `Resolve-WipeWritableLogPath` 的写探针 [L570-L602](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L570-L602) | 非阻断，但影响审计 | 指定 `-LogPath` 到可写目录 | **唯一副作用**：创建并删除探针文件；需在文档披露 |
| 5 | 磁盘空间 | `Get-PSDrive` / `Get-CimInstance Win32_LogicalDisk` | 非阻断 | 空间不足时 `cipher /w`/VSS/日志可能失败 | 只警告，不设硬阈值 |
| 6 | 路径/链接汇总 | 复用计划枚举的 `missing/scope-excluded/link/error` 统计 | 非阻断 | 看 `[MISSING]/[ERROR]` 明细 | 不重复实现路径检查 |
| 7 | 服务状态 | `Get-Service TokenBroker/wlidsvc/NgcSvc`（仅当选中 M20） | 非阻断，但 M20.5/M20.7 可能失败 | 先关闭相关应用/确认服务可停 | 服务清单见 M20 目录 [L1560-L1588](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1560-L1588) |
| 8 | OS build / edition / 长路径 | `[Environment]::OSVersion`、`CurrentBuildNumber`、`LongPathsEnabled` | 非阻断 | 长路径未启用时深层目录可能失败 | 为未来 `not-applicable` 做准备 |

**可选补充（按选中模块条件执行）**：

- WSL 发行版枚举（只读注册表，不启动 WSL）；
- 事件日志可用性/语言（仅 M20.8）；
- 会被终止的进程（浏览器/IM）是否在运行（DryRun 已有）；
- Appx 预配应用是否可重置（仅 M20.4）。

**明确不做**：

- 不检查/修改 Defender、防火墙、篡改防护、UAC、审计策略；
- 不自动提权、不自动改执行策略、不自动解除 MOTW；
- 不做“一键修复”；
- 不联网检查版本/证书/最新版。

**优先级**：P1-4。成本 `S–M`，风险低，冲突无；它把“跑到一半才失败”提前到“执行前就知道”，符合“更可预期”。

---

### 3.5 覆盖缺口：Prefetch / Timeline / InputPersonalization

| 目标 | 隐私价值 | 成本 | 风险 | 与单文件定位冲突 | 结论 |
|---|---|---|---|---|---|
| **Prefetch**（`C:\Windows\Prefetch`） | 中：应用执行痕迹，偏取证；普通用户不可感知 | `S–M` | 高：需管理员；SSD/策略下常已关闭；删后可能影响启动预读；Windows 会重建；容易被理解为“反取证” | 低（本机操作） | **不进 vNext**；P3 可选、默认关闭、明确不宣传“无痕” |
| **Timeline / ActivitiesCache** | 中–高：活动时间线，用户可感知 | `M` | 中：Win11 已弱化/移除 Timeline，需版本判定；DB 常被占用；删后可能重建 | 低 | **不进 vNext**；P3，且必须先有 `not-applicable` |
| **InputPersonalization**（输入法自学习/用户词典/云剪贴板线索） | 中：输入历史、用户词典；用户可感知 | `M` | 中：路径/服务随版本变化；可能云同步；删除会重置输入习惯 | 低 | **不进 vNext**；P3（或目标组模型后的 P2），默认关闭 |

**其他已核实的覆盖缺口（P3，不放进 vNext）**：

- Windows 侧 GitHub CLI `%APPDATA%\GitHub CLI\hosts.yml` 未覆盖（M21 只覆盖 WSL 内 `~/.config/gh/hosts.yml`）；
- gcloud `application_default_credentials.json` 未覆盖（当前只覆盖 `credentials.db`/`legacy_credentials`）；
- WebView2 应用数据（`EBWebView`）未覆盖；
- UserAssist / BAM / SRUM / Amcache / MuiCache 等取证痕迹——**不建议默认加**，它们是“取证痕迹”而非用户可感知的个人内容，加入会扩大删除面并引发“反取证”定位争议。

**产品化原则**：

- 新增覆盖一律“可选、默认关闭、有风险级、有适用系统、有 `not-applicable` 状态”；
- 不改变默认 21 个模块的行为；
- 不用“覆盖率”作为版本卖点；这类工具的卖点是“可控与可信”；
- 如果一定要在 vNext 提覆盖缺口，只在 README “明确不做”里写清原因，不放进版本范围。

---

### 3.6 单文件/离线/无遥测/默认当前用户的边界保持与 CI 静态断言

#### 边界与现状

| 边界 | 现状证据 | 如何保持 | 建议的 CI 断言 |
|---|---|---|---|
| **单文件** | 仓库根只有 `PersonalDataWipe.ps1`、README、VERSION、LICENSE、tests、.github | 不引入 `.psm1`/`.psd1`/`Modules/`/`lib/`/安装器 | 断言根目录不存在 `*.psm1`/`*.psd1`/`Modules/`/`lib/`；脚本不使用 `Import-Module`/`#requires -Modules`/`Install-Module` |
| **离线/无网络** | 已有“无网络调用”断言 [tests L445-L447](file:///workspace/PersonalDataWipe-c8zpbe4u/tests/PersonalDataWipe.Tests.ps1#L445-L447) | 不引入任何网络 cmdlet/类型/别名 | AST 断言禁用 `Invoke-WebRequest`/`Invoke-RestMethod`/`Net.WebClient`/`HttpClient`/`Start-BitsTransfer`/`Send-MailMessage`，以及别名 `iwr`/`irm`/`curl`/`wget` |
| **无遥测** | 无遥测代码；无网络即无遥测 | 不引入 Application Insights/Google Analytics/自建上报 | 断言不存在 `System.Net.Mail`、`ApplicationInsights`、`Send-MailMessage`、`UploadString`、`DownloadString` |
| **默认仅当前用户** | 危险开关默认 false [L171-L188](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L171-L188)；作用域根仅当前用户 [L1048-L1096](file:///workspace/PersonalDataWipe-c8zpbe4u/PersonalDataWipe.ps1#L1048-L1096) | 不新增默认 `-AllUsers`/其他盘/可移动盘/机器级 | Pester 调用 `Initialize-WipeState`（默认选项）断言 `AllowedPathRoots` 只含 `USERPROFILE/APPDATA/LOCALAPPDATA/TEMP`；断言危险 switch 无 `= $true` 默认值 |
| **不绕过安全机制** | 无 `Set-ExecutionPolicy`/`Unblock-File`/`Set-MpPreference`；原生命令走 `Invoke-NativeCommand` [L499-L505](file:///workspace/PersonalDataWipe-c8zpbe4u/tests/PersonalDataWipe.Tests.ps1#L499-L505) | 不自动改策略/提权/关 Defender | AST 断言禁用 `Set-ExecutionPolicy`/`Unblock-File`/`Set-MpPreference`/`Add-MpPreference`/`Set-NetFirewallProfile`/`netsh advfirewall`/`bcdedit`/`Start-Process -Verb RunAs` |
| **不承诺物理不可恢复** | README 安全声明 [README.md](file:///workspace/PersonalDataWipe-c8zpbe4u/README.md#L41-L57) | 不做多次覆写、不宣称“防取证” | 文档断言：README 必须保留“逻辑删除/不是防取证级擦除/SSD 不保证”表述；代码不得出现 `DoD 5220`/`Gutmann`/`不可恢复` 之类承诺 |
| **不处理他人数据** | Appx `-AllUsers` 被阻止；文件侧只当前用户 | 不开放任意选用户/批量多机 | 断言 `Get-AppxPackage` 无 `-AllUsers`；断言无 `Get-CimInstance Win32_UserProfile`、无 `Get-ChildItem C:\Users\*`；HKU 路径必须受 `$AllUsers` 保护 |

#### 建议新增的 CI 静态断言（按优先级）

| # | 断言 | 目的 | 实现方式 |
|---|---|---|---|
| 1 | **危险参数默认 false** | 防止某次改动把 `-AllUsers`/`-IncludeOtherDrives`/`-SystemWide`/`-SecureErase`/`-Yes` 变成默认开启 | AST 读 `param()` 默认值；Pester 断言 `New-WipeOptions` 默认值 |
| 2 | **无网络 cmdlet/别名/类型** | 防止通过别名或 `System.Net` 绕过现有正则 | AST `CommandAst.GetCommandName()` + 类型字面量；覆盖 `iwr/irm/curl/wget` |
| 3 | **无安全机制修改** | 保持“不绕过系统安全机制” | AST 禁用命令清单（见上表） |
| 4 | **无服务/计划任务/防火墙创建** | 防止从清理工具变成驻留工具 | 禁用 `New-Service`/`sc.exe create`/`Register-ScheduledTask`/`schtasks /create` |
| 5 | **无外部模块/脚本/动态执行** | 保持单文件、可审阅 | 禁用 `Import-Module`/`Install-Module`/`#requires -Modules`/`Invoke-Expression`/`Add-Type` |
| 6 | **无 URL 出现在可执行代码** | 防止未来加入下载/上报 | AST 只检查 `StringConstantExpressionAst`，排除注释/文档；允许 `.NOTES` 中的项目 URL |
| 7 | **计划/预览/Doctor 函数无破坏性动词** | 保证只读路径永远只读 | 扩展现有 `Plan.Tests` 的命令黑名单，覆盖 `Set-*/New-*/Start-*/Stop-*/Remove-*/Clear-*/Register-*` |
| 8 | **重试只读 `TargetId`** | 防止报告被篡改变成任意删除入口 | 若实现 `-RetryFailed`，断言 `Remove-PathSafe` 的路径参数不来自 `ConvertFrom-Json` 的 `Target` 字段；用单元测试 + 代码审查双保险 |
| 9 | **默认作用域只当前用户** | 防止默认扩大 | Pester 调 `Initialize-WipeState`（默认）断言 `AllowedPathRoots`；断言无 `Win32_UserProfile` 枚举 |
| 10 | **Appx 不碰 `-AllUsers`** | 防止破坏其他账户包注册 | 已有断言 [tests](file:///workspace/PersonalDataWipe-c8zpbe4u/tests/PersonalDataWipe.Tests.ps1#L433-L443)，保持 |
| 11 | **文档与实现同步** | 防止 README 继续写“共用同一份目标目录”而实现是双轨 | 断言 README 必含“整目录删除/不保留书签/不保留 SSH 私钥”与“计划为静态快照，实际以 DryRun 为准”；发版检查清单 |
| 12 | **单文件结构** | 防止引入构建链/依赖 | 断言根目录文件白名单；断言脚本内无 `package.json`/`node_modules`/`requirements.txt` 引用 |

**注意**：CI 静态断言是“防回归”，不是“证明安全”。真正的高风险改动（删除原语、路径护栏、作用域）仍必须人工审阅 + Pester 行为测试。

---

## 4. 分级清单

### 4.1 立项（跨版本，先决策再拆需求）

| 编号 | 决策项 | 用户价值 | 成本 | 风险 | 与单文件定位冲突 | 结论 |
|---|---|---|---|---|---|---|
| **X1** | **执行模型单一真相源**：计划目录只做展示，还是让模块函数消费目录/目标组，使“计划 = 执行” | 决定 L2 组选择能否安全实现；消除预览与执行漂移 | `L–XL`（21 个模块、约 352 条目录、146+ 删除调用点） | 高：触碰删除路径与顺序，回归面大 | 中：仍是单文件，但文件更长、结构更复杂 | **立项，不进 vNext**；vNext 先用“对账 + 静态测试”缓解；在 L2 选择前必须决策 |
| **X2** | **选择粒度边界**：只允许 L1 视图分组 / L2 独立目标块 / 永不允许 L3 目录内文件选择 | 防止“保留书签/私钥/激活”的假承诺；给后续需求划红线 | `S`（决策）+ `M`（文档/测试） | 低 | 无 | **立即立项并写入 README/需求模板**；vNext 只做 L1 |
| **X3** | **结果 schema 是否成为稳定契约**：`SchemaVersion`、状态词表、`TargetId` 算法、兼容策略 | 让结果可归档、可对比、可自动化；是重试的前提 | `M` | 中：schema 一旦发布就要兼容；隐私字段要固定 | 低：多一个报告文件，不引入依赖 | **立项后 P1 落地**；先冻结 v2 字段再写代码 |
| **X4** | **场景档的承诺边界**：是否允许档名暗示“保留资料/保留书签/保留激活” | 防止把“选择简写”卖成“数据迁移/保留承诺” | `S` | 低 | 无 | **立项结论：不允许**；场景档只能叫“删什么”，不能叫“留什么” |

### 4.2 P1（vNext 不带就不该发）

#### P1-1 · 确认页 2.0：删除单位 + 分组 + 风险/内容标签 + 真实路径

| 维度 | 评估 |
|---|---|
| **用户价值** | 高：把“318 项目标”翻译成“这些是整目录、里面有书签/密码/私钥、属于 M19 Android、风险不可逆”；交互式能看到真实路径，真正能核对 |
| **成本** | `S–M`：只改计划元数据与渲染，不改删除原语；M20 加入展开列表 |
| **风险** | 低–中：标签写错会误导（比不写更糟）；真实路径显示可能被截图外发；需要测试锁定标签与模块的对应关系 |
| **与单文件定位冲突** | 低：仍是单文件、零网络；只是渲染层变长 |
| **验收标准** | 1) 每个目录目标显示 `整目录` 或 `逐项删除（父目录保留）`；2) 整目录显示“未列出的 N 项也会删除”；3) M19/M20 显示 `Group`（复用 `Stage`）；4) M20 至少展开 OneDrive/Office Licensing/Ngc；5) 交互式默认真实路径，日志/报告仍脱敏；6) 删除调用次数与 v2.3.0 一致 |

#### P1-2 · 计划与执行对账 + 文案纠偏

| 维度 | 评估 |
|---|---|
| **用户价值** | 中–高：用户能知道“确认页的 N 项”和“DryRun 实际枚举的 M 项”为什么不同；不会把静态快照当成执行真相 |
| **成本** | `S`：在确认页尾部/ DryRun 汇总增加对账行；修正 README“共用同一份目标目录”的过强表述 |
| **风险** | 低：只影响展示与文档；但必须诚实标注“计划是静态快照”，不能继续暗示完全一致 |
| **与单文件定位冲突** | 无 |
| **验收标准** | 1) 确认页明确“静态计划，实际以 DryRun/执行日志为准”；2) DryRun 输出按模块的 `计划数 vs 实际数` 差异；3) `HKU\S-1-5-21-*` 在未开 `-AllUsers` 时预览显示 `[SCOPE]` 或明确标注“执行时将排除”；4) M02 预览标注“按盘符动态枚举”；5) README 同步修正 |

#### P1-3 · 逐目标结构化结果（不含重试）

| 维度 | 评估 |
|---|---|
| **用户价值** | 高：执行后能核对每个目标；失败项有分类；支持“计划 vs 结果”对比；可作为 Issue 附件（脱敏后） |
| **成本** | `M–L`：删除原语需要记录目标结果；summary schema 扩展；控制台汇总改造 |
| **风险** | 中：报告含路径（隐私）；逐目标记录增加内存/IO；状态词表若与 DryRun 不一致会误导 |
| **与单文件定位冲突** | 低–中：多一个报告产物，不引入外部依赖；报告文件本身可被用户删除 |
| **验收标准** | 1) `*.summary.json` 含 `SchemaVersion/RunId/Mode/Scope/Summary/Modules/Targets[]`；2) 目标含 `TargetId/Group/Action/Status/ErrorCategory/Retryable`；3) DryRun 与真实运行共用 schema，仅 `Mode` 不同；4) 默认脱敏，`-FullReport` 才保留原始路径；5) 退出码仍为 0/2/3/4；6) 进程未退出时目标 `blocked` 并跳过删除（fail-closed） |

#### P1-4 · Doctor 最小体检（并入 DryRun Preflight）

| 维度 | 评估 |
|---|---|
| **用户价值** | 中–高：执行前知道权限/磁盘/服务/日志/路径/链接/PS 版本/长路径是否会成为阻断；减少“跑到一半失败” |
| **成本** | `S–M`：只读检查 + 报告小节；复用现有路径/服务枚举 |
| **风险** | 低：只读；但写探针是唯一副作用，需披露；版本判定错误可能误报 |
| **与单文件定位冲突** | 无：不新增网络/外部依赖/执行路径 |
| **验收标准** | 1) `-DryRun` 报告含 `Preflight` 8 项；2) 每项 `blocking/non-blocking` + 建议；3) 不自动修改任何系统设置；4) `-Doctor` 只是只读别名；5) 报告首尾保留隐私提示 |

### 4.3 P2（vNext 之后第一个迭代主力）

| 编号 | 能力 | 用户价值 | 成本 | 风险 | 与单文件定位冲突 | 结论 |
|---|---|---|---|---|---|---|
| **P2-1** | **L2 目标组选择**：`-ExcludeGroup M07.Chrome`、`M15.SSH`、`M19.Containers`、`M20.8`；`-Modules M07` 仍等于全部组 | 高：第一次能“只清 Chrome 不清 Firefox”“清 token 不动 Docker/Android”“清账户不清事件日志” | `L`（需模块函数消费选择；依赖 X1） | 高：部分目标块导致应用状态不一致；组与代码漂移；向后兼容 | 中：文件更长、结构更复杂 | **P2 主力**；每迁一个组跑护栏测试；M20.8 可优先 |
| **P2-2** | **场景档（仅组选择之后）**：`sell-all`、`browser-full`、`credentials-only` 等，仅 `-DryRun` | 中：少背参数；团队/二手商可沉淀流程 | `M` | 中：档名容易被当承诺；必须打印删/留/不可逆 | 低（内置表） | **P2**；不做“换机前/共用电脑”承诺型档 |
| **P2-3** | **`-RetryFailed`**：只读 `TargetId`、PlanHash/Scope 校验、fail-closed、只写新报告 | 中：文件占用时不用整轮重跑 | `M` | 中–高：报告是外部输入；目标漂移；误删放大 | 中：新增报告解析入口 | **P2，条件做**；先完成 P1-3 与 fail-closed |
| **P2-4** | **按盘选择 `-Drive D:` + 影响面预览** | 中：只清指定盘，避免 `-IncludeOtherDrives` 一次放开所有盘 | `M` | 中：可移动盘可能是他人数据；盘符变化；根护栏需同步收窄 | 低 | **P2**（沿用第 2 轮结论） |
| **P2-5** | **Win10/11 适用性 + `not-applicable`** | 中：避免“注定失败”的模块计入失败；事件日志缺失不再误导 | `M` | 中：版本判定错误会静默跳过；测试覆盖有限 | 无 | **P2**；必须显式列出跳过原因 |
| **P2-6** | **元数据快照 + 备份提醒清单** | 中：让用户知道“刚删了什么/本应备份什么”；不承诺恢复 | `S–M` | 低：清单含路径；快照无内容，价值有限 | 低 | **P2**；不做自动凭据备份 |
| **P2-7** | **M20.8 事件日志独立/默认关闭** | 高：清账户不再默认清 Security/System 日志，降低企业/审计冲突 | `S–M` | 中：行为变更需 release notes；`-Modules M20` 需保持旧行为 | 无 | **P2**；可作为 P2-1 的首个组 |
| **P2-8** | **模块边界安全停止**：`-StopOnError` 或每个模块结束后可中止，Ctrl+C 后不再启动下一个模块 | 中：出现失败/进程占用时及时停下，减少半删除；符合“更可停止” | `S–M` | 中：中止后状态不完整，需要结果报告说明“未执行模块” | 低 | **P2**；不改变单模块内部顺序 |

### 4.4 P3（有价值但可无限期推迟）

| 编号 | 能力 | 用户价值 | 成本 | 风险 | 与单文件定位冲突 | 结论 |
|---|---|---|---|---|---|---|
| **P3-1** | **Prefetch** 可选清理 | 低–中：执行痕迹 | `S–M` | 高：管理员、反取证争议、启动影响 | 低 | 不进 vNext；默认关闭、明确不宣传“无痕” |
| **P3-2** | **Timeline / ActivitiesCache** | 中：活动时间线 | `M` | 中：Win11 弱化、DB 占用 | 低 | 不进 vNext；需 `not-applicable` |
| **P3-3** | **InputPersonalization** | 中：输入习惯/词典 | `M` | 中：路径/版本/云同步 | 低 | 不进 vNext；目标组模型后再评估 |
| **P3-4** | **HTML 报告** | 中：归档/演示更直观 | `S` | 低–中：多一种格式；外链会破坏离线 | 低 | 暂不做；若做必须自包含、无 CDN |
| **P3-5** | **代码签名（Authenticode）** | 高：消除执行策略/MOTW 教学 | `L`（证书+流程） | 中–高：成本/私钥/CI 签名/吊销 | 高 | 不进 vNext；先用 SHA256 + Release 来源说明 |
| **P3-6** | **外部 profile JSON** | 高级自定义 | `M` | 高：任意删除入口 | 中 | 暂缓；若做必须封闭 schema、禁止 `paths/commands/scripts` |
| **P3-7** | **跨重启续跑 / 长期 journal** | 低：断点续跑 | `M–L` | 高：状态文件含路径、目标漂移 | 中 | 不做；只做同报告内重试 |
| **P3-8** | **按用户选择 / 企业退役 / 多机批量** | 低（个人自用）/ 高（IT） | `M–XL` | 高：他人数据、合规、半清理 | 中–高 | 不做；保持“当前用户 + 显式预览” |
| **P3-9** | **M07 文件级部分删除**（保留书签/密码） | 高（真正“换机保留书签”） | `M–L` | **高**：profile 一致性、同步回写、真机验证 | 低 | **P3/不做**；与 L3 冲突，需单独立项 |
| **P3-10** | **多语言（en-US）** | 中：打开非中文用户 | `L` | 中：双维护、漂移 | 低 | 推迟 |

---

## 5. vNext 最小清单（4 项）

> 目标：**不改删除范围、不新增模块、不引入网络/依赖**，只让“确认—执行—核对”闭环变得可信。四项可独立交付，但建议按 1 → 2 → 3 → 4 排序。

| # | 条目 | 用户价值 | 依赖 | 可验证验收标准 |
|---|---|---|---|---|
| 1 | **确认页 2.0**（P1-1） | 看懂“整目录/逐项、含什么、风险多大、属于哪个组”；交互式看到真实路径 | 无 | 每个目录目标显示删除单位；整目录显示“未列出的 N 项也会删”；M19/M20 显示 `Group`；M20 展开 OneDrive/Office/Ngc；交互式真实路径、日志脱敏；删除调用次数不变 |
| 2 | **计划—执行对账 + 文案纠偏**（P1-2） | 知道确认页是静态快照，DryRun 才是实际枚举；不再被“同一份目录”误导 | #1 | 确认页标注“静态计划，实际以 DryRun 为准”；DryRun 输出计划数 vs 实际数差异；`HKU\S-1-5-21-*` 未开 `-AllUsers` 时显示 `[SCOPE]`/说明；M02 标注按盘动态；README 修正 |
| 3 | **逐目标结构化结果**（P1-3） | 执行后逐项核对；失败有分类；可对比计划与结果 | #1（需要 `TargetId/Group`） | `*.summary.json` 含 `SchemaVersion/RunId/Mode/Scope/Summary/Modules/Targets[]`；目标含 `TargetId/Group/Status/ErrorCategory/Retryable`；DryRun 与真实共用 schema；默认脱敏；退出码 0/2/3/4；进程未退出 fail-closed |
| 4 | **Doctor 最小体检**（P1-4） | 执行前知道哪些项会因权限/磁盘/服务/日志/路径/链接/PS 版本/长路径失败 | 可与 #1 并行 | `-DryRun` 含 `Preflight` 8 项；每项 `blocking/non-blocking` + 建议；不自动修复/提权/改策略；`-Doctor` 只读别名；隐私提示 |

**横切要求（完成定义）**：

- **不改删除范围**：`Remove-PathSafe` / `Remove-RegistryKey` / 服务 / Appx / WSL 的调用点数量与语义保持不变；任何“看起来像排除”的能力不得在 vNext 出现。
- **向后兼容**：`-Modules` / `-Exclude` / 无参数默认全量 / 退出码 `0/2/3/4` 不变；新增字段只做增量。
- **文档同步**：README 必须同步“确认页 2.0 字段说明”“计划是静态快照”“M20 也展开”“M20.8 事件日志影响”；提交说明注明文档已更新。
- **测试**：Pester 增加“删除单位/组标签/风险标签/真实路径/对账/结果 schema/Doctor 只读”断言；CI 保持 5.1 + 7 双版本；不执行真实清理。
- **隐私**：确认页默认脱敏仅用于日志/报告；交互式真实路径需显式提示“请勿截图外发”；结果报告默认脱敏。
- **边界静态断言**：新增 3.6 表中的 1–7 条；至少先做“危险参数默认 false、无网络别名、无安全机制修改、无外部模块/动态执行、计划/Doctor 函数无破坏性动词”。

---

## 6. 明确不做清单

### 6.1 产品红线（永远不做）

1. **不上传、不遥测、不匿名统计、不“使用数据改进产品”**——包括“只上传模块计数”这类看似无害的形式。无网络调用是硬边界。
2. **不做远程控制/远程下发/集中管理端/监听端口/常驻服务/自动更新**。一旦有控制通道，它就是攻击面。
3. **不绕过系统安全机制**：不自动改执行策略、不自动 `Unblock-File`、不关 Defender/篡改防护/审计策略、不自动提权、不提供“一键 Bypass”。
4. **不处理真实第三方个人数据**：不默认清其他用户 profile、不默认可移动盘/外接硬盘、不提供批量多机；涉及他人数据必须显式开启 + 执行前列出影响面。
5. **不承诺“防取证/物理不可恢复”**：不做多次覆写、不宣称“数据恢复软件也恢复不了”、不把“删注册表”表述为“擦除”。
6. **不做“自动凭据备份”**：备份 password vault/私钥/浏览器密码再删除，与“清理凭证”目标自相矛盾；只做备份提醒清单。
7. **不把系统还原点当“撤销”**：`Checkpoint-Computer` 不是数据备份，恢复它可能还原已清理的账户/凭据。
8. **不做 GUI/安装包/服务/托盘常驻/模块市场/模块热加载/构建链**。单文件免安装是最大分发优势。

### 6.2 本版不做（明确排除在 vNext 之外）

- **L3 目录内文件级选择**：保留书签、`.ssh/config`、`authorized_keys`、Android keystore、Office `Licensing` 等；vNext 不提供任何“保留某个文件”的开关。
- **场景档**：`换机前`、`共用电脑`、`只清浏览器` 等承诺型/易误导档；最多做 DryRun-only 的 `browser-full` 模板，且不作为主卖点。
- **`-RetryFailed`**：P2；vNext 只做逐目标结果，不做报告驱动的重试。
- **跨重启续跑 / 长期 journal**：不做。
- **Prefetch / Timeline / InputPersonalization**：不进 vNext；前两者 P3/倾向不做，InputPersonalization 目标组模型后再评估。
- **M20.8 默认关闭/独立选择**：P2；vNext 只在确认页明确标注“事件日志是机器级、会影响其他用户”。
- **HTML 报告、代码签名、外部 profile JSON、按用户选择、多机批量、M07 文件级部分删除、i18n**：P3/不做。
- **第 22 个“新清理模块”作为版本卖点**：vNext 只做可控性与可核对性，不做覆盖率。
- **Doctor 自动修复/自动提权/Defender 检查**：不做。

---

## 7. 需要确认的决策点

| # | 决策 | 选项 | 影响 |
|---|---|---|---|
| **D1** | **vNext 的选择粒度** | 只做 L1 视图分组（推荐）/ 直接做 L2 组选择 / 做 L3 文件级 | L1 安全、成本低；L2 需 X1；L3 与整目录删除冲突，明确不做 |
| **D2** | **执行模型是否统一** | 保持双轨 + 对账（推荐 vNext）/ 目录驱动执行（X1） | 双轨快但漂移；目录驱动可解锁选择，但回归面大 |
| **D3** | **结果 schema 是否现在冻结** | 冻结 v2（推荐 P1）/ 先只做控制台汇总 | 冻结后才能做重试与自动化；不冻结则结果仍不可机读 |
| **D4** | **场景档是否进 vNext** | 不进（推荐）/ 只做 DryRun-only 模板 | 模块级粒度下承诺型档会误导；只读模板价值有限 |
| **D5** | **M20.8 事件日志默认值** | 保持现状（`-Modules M20` 含）/ 默认关闭 / 独立组 | 影响共享机/企业审计；建议 P2 独立组，vNext 只做标注 |
| **D6** | **覆盖缺口是否进 vNext** | 不进（推荐）/ 只加 InputPersonalization | 前两者争议大；InputPersonalization 也应在目标组模型后 |

---

## 8. 交接建议（给开发/测试的需求卡）

本轮只做产品/能力分析，不落实现。需求卡建议固定字段：

```text
需求 ID / 标题
用户场景（谁、在什么时刻、想达成什么）
作用域与不可逆声明（哪些数据会被动、是否可恢复）
可验证验收标准（3–5 条，可在真机或 CI 判定）
降级方案（失败时用户看到什么、能否只重试失败项）
不做范围（明确排除项）
```

对本项目额外加四条硬约束：

1. **任何改变“会删除哪些路径”的改动，必须在同一 PR 更新 DryRun 目标清单快照与 README**，否则视为未完成。
2. **任何新增选择/配置能力，只能引用内置目标 ID；禁止从配置文件/命令行接收自定义删除路径**。
3. **任何“确认页/Doctor/结果”改动，不得改变删除调用点数量与顺序**；用 Pester golden 测试锁定。
4. **任何新增输入文件（重试报告/preset）都必须按不可信输入处理**：只读 ID、做作用域/哈希校验、失败 fail-closed。

---

## 9. 只读证明与产物

| 项 | 结果 |
|---|---|
| 是否执行脚本本体 | **否**（未运行 `PersonalDataWipe.ps1`，未跑 DryRun/TestMode） |
| 是否做删除/清理类操作 | **否**（未触碰任何个人数据） |
| 是否运行 Pester / CI | **否**（仅静态阅读测试文件与 workflow） |
| 是否联网/安装依赖 | **否** |
| 是否修改代码/测试/README/VERSION | **否**（未编辑任何受版本控制的文件） |
| 仓库基线 | `main` / `0c628f5`；审阅开始时 `git status --porcelain` 为空 |
| 阅读文件 | `PersonalDataWipe.ps1`（参数/选项/退出码/确认/报告/计划枚举/删除原语/M07/M15/M19/M20/M21/主流程）、`README.md`、`VERSION`、`tests/PersonalDataWipe.Tests.ps1`、`tests/PersonalDataWipe.Plan.Tests.ps1`、`tests/PersonalDataWipe.Privacy.Tests.ps1`、`tests/PersonalDataWipe.Golden.Tests.ps1`、`.github/workflows/ci.yml`、`round1-extensibility.md`、`round2-extensibility.md` |
| 产出 | 本文件 `round3-extensibility.md`（共享目录）；工作区副本 `review/round3-extensibility.md`（仅审阅产物，不属于代码） |

---

**最终判断**：v2.3.0 解决了“看不见”的问题，但“看懂、可对账、可审计”还没解决。第 3 轮不应把重点放在“更细的选择”上：**L1 视图分组可以做，L2 组选择要先立项，L3 文件级选择明确不做**。vNext 做四件事即可：**确认页 2.0（语义/分组/风险/真实路径）+ 计划与执行对账 + 逐目标结果 + Doctor 最小体检**。场景档、失败重试、Prefetch/Timeline/InputPersonalization 以及任何会改变删除范围的能力，都应留在 vNext 之外。
