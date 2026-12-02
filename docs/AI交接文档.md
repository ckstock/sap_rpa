# SAP 财务管报自动化 AI 交接文档

## 项目定位

本项目包含网页卡片、定时任务、Windows 本地 API、SAP GUI VBS 自动化、NCo/RFC 取数、ALV 保存/Excel 导出、组织归档、钉钉通知和统计报表。改动必须同时检查前端、API、数据库快照、执行队列、SAP 脚本、导出归档、通知与功能说明书。

## 代码与运行目录

- Git 仓库：D:\RPA\RpaProject
- GitHub：https://github.com/ckstock/sap_rpa
- 正式运行根目录：D:\RPA
- 网关：RpaProject/gateway
- 本地 API / SAP 启动器：RpaProject/网页启动登录/SapWebLauncher
- VBS：RpaProject/网页启动登录/transactions；正式副本 D:\RPA\transactions
- 安装包：RpaProject/上线安装包
- 启动脚本：RpaProject/启动脚本
- 定时任务集中管理：RpaProject/tools/schedule-admin
- 功能说明书：RpaProject/SapRpa_V2_功能说明书.html
- 复盘：RpaProject/反思.md

运行目录可能有旧副本。经过测试的仓库源码才是发布源，不能把旧运行副本直接覆盖回仓库。ALV 看门狗的维护验证、部署与回滚入口见 `docs/ALV导出故障恢复.md`；是否已上线必须核对该次部署结果，不能仅看候选自测。

## 禁止提交

不得提交密码、Token、Cookie、个人访问令牌、config.local.json、SQLite/数据库、日志、临时 VBS、证书私钥、共享目录凭据、bin/obj/node_modules、打包 EXE 和其他构建产物。

## SAP 连接

必须同时保留 direct 和 messageServer 两种模式。

- direct：appServerHost/ipAddress + systemNumber/instanceNumber + systemId
- messageServer：messageServerHost + messageServerService + systemId + logonGroup
- 两种模式均包含 client、user、password、language，可选 sapRouter
- NCo 映射 MessageServerHost、MessageServerService、SystemID、LogonGroup
- SAP GUI 使用 sapshcut 的消息服务器/登录组参数
- 切换 T/P/其他已保存系统时选择已有配置，不强制重复录入

## API 与桌面会话

可视化模式在 marcus 交互会话运行，SAP GUI 可见；后台模式可无人值守，但堡垒机桌面看不到 GUI。切换前确认队列为空。健康 API 不因其他堡垒机用户登录而重启。服务器重启后的恢复策略以当前计划任务为准。

切换 SAP 测试/正式系统配置前也必须确认执行和排队队列为空，避免已经按旧系统测试日期生成的 run 在新系统执行。

## 定时任务核心约束

- 每条任务使用唯一 ID，创建时保存完整执行快照；基础卡片配置之后变化不得反向改写已保存任务。
- 只有用户编辑该任务并保存时，才按任务 ID 更新数据库和调度时间。
- 删除任务同时删除数据库记录、调度器登记和尚未开始的排队项。
- 普通用户只查看和管理自己创建的任务；集中管理工具用于离职人员和异常任务清理。
- 同名卡片或相同参数不能以业务键互相覆盖，所有权和任务 ID 必须进入唯一性与查询条件。
- 定时任务日期类型保存在 `params.scheduleWeekMode`：缺省/`previous` 为上周，`current` 为本周；触发时按服务器日期算完整周一至周日，随 run 入队冻结。仅 `test888` 显式测试日期覆盖优先。不得改动 SAP 保存、跨月拆分或 Excel 归档规则。
- 跨年周的 `ZFI072A` 年周入参使用 ISO 周所属年份；其他卡片保留原年度口径。Excel 归档若年周组合与 `period` 不在同一自然周，以实际 `period` 定位归档周，防止归入前一年的同号周。
- 执行前提醒、开始、完成/失败通知遵循同一串行执行语义。

## SAP 与导出关键规则

- 当前有效发布：2026-12-02 19:37:51 已完整部署，包含同账号同 Session 全部 Excel 清零和登录异常熔断。正式 DLL `4F57DFB9F7FE638D804C96B5891426C09984B835C11E033E593D9ABF1FB4DFC1`；`deployment-backups/20261202-192140-alv-watchdog/result.json` 为成功，14 个正式文件哈希匹配，API/serial 队列/监控/网页正常，无残留 Excel/SAP。真实探针第二轮命中 Excel 关闭超时并强杀 pid3992，随后有效 XLSX 校验成功。下方按时间记录的“未部署”均为历史状态，不是当前结论。
- 卡片带“（保存）”表示 VBS 必须真实点击 SAP 保存按钮；Excel 导出不能替代 SAP 保存。
- ALV 导出阶段由 C# 外层看门狗独立计时 600 秒，VBS 内部等待 610 秒；超时后停止当前 VBS，强制清理专用执行账号在当前 Windows Session 的全部 Excel 并确认清零，再结束预先确认系统/客户端/账号、Windows Session、进程启动时间一致且不混用其他账号的 `sapgui.exe` / `saplogon.exe`，不依赖 auto logout 弹窗或 SAP COM 正常响应。身份不能确认或 Excel 未清零时暂停队列。ZFI057 不继续后续工厂或步骤；当前失败任务结果落库后，先执行独立的仅登录恢复，强制 SAP takeover。只有恢复成功才领取下一条业务任务；恢复失败保留剩余 queued，不消费下一任务。暂停原因在 `/api/queue/status`；人工确认旧进程已退出、登录问题解决后重启 API。
- 2026-12-02 发布复核：基础看门狗已于 17:55 正式部署，`deployment-backups/20261202-175511-alv-watchdog/result.json` 为成功；真实维护探针已验证只读导出、强制清理、重登和第二次有效导出。随后补充通用登录异常熔断：普通登录失败或 SAP 会话断线时不继续消费队列，已准备好的导出重登恢复优先。补丁后隔离自测 133 PASS / 0 FAIL、JS 24 项通过，模态及 Excel 关闭模拟回归通过；新补丁是否已部署须检查最新部署结果和正式 DLL 哈希，不能复用旧探针证明新 DLL。曾修复 SessionLooksReady 局部错误处理及 Excel 正常关闭误判。不要把模拟测试或真实强制退出/重登说成已人为复现服务端 auto logout。
- ALV Excel 不得仅凭文件存在/大小稳定认定成功：VBS 等待文件大小连续稳定并尝试通过 COM 关闭目标工作簿，正常路径不强杀 Excel；C# 校验 XLSX 容器结构后才允许归档。文件缺失、仍被 Excel 占用或校验失败时标记技术失败并保留暂存文件。
- 会话熔断补丁的本次管理员部署请求长时间未确认，已取消调用进程，正式版本仍为 17:55 基础版。为拒绝迟到的旧 UAC 请求，当前部署命令必须同时带 `-ConfirmMaintenance -ReleaseId alv-session-circuit-20261202`，缺失发布代号会在任何维护动作前拒绝。请按 `docs/ALV导出故障恢复.md` 重新执行，并验证新发布结果；不要声称本补丁已上线。
- 18:43 用户执行维护脚本，探针第一次导出已生成文件，但正常关闭 Excel 的确认超时而 exit=8；部署目录 `20261202-184342-alv-watchdog` 的 result 为失败，旧正式 API 已恢复。探针启动已改为一次性 marcus `Interactive + Limited` 任务，与正式执行器令牌一致；探针拒绝 elevated，增加 PID/启动时间回执和退出清理；共享 ALV 助手记录具体 COM 关闭错误。构建、回归与契约测试需通过后重新维护验证，不认定权限差异为已证实根因，不把当前候选误报为正式部署完成。
- 18:54 第二次失败为普通权限登录无法取得 SAPGUI，未执行报表。仍存在 18:43 高权限启动的 saplogon。新增管理员 preflight 调用探针 `--cleanup-visible-sessions`：只实时捕获并清理匹配机器人身份的 SAP 进程，绝不高权限登录/导出；后续继续普通权限探针，错误原文自动打印。修改未自动部署，最新正式 DLL 仍为基础版。以最新 result.json 为准。
- 18:58 探针第一轮有效导出、清理和重登通过，第二轮 Excel 关闭超时，正式文件仍未替换。补充 `AlvForceCloseExportedExcelProcess`：正常关闭超时后，强制结束精确完整 XLSX 路径、同 Windows 所有者和 Session 的 Excel 并等待退出；仅批准的本机暂存目录。共享助手及 ZFI072A/ZFI072N 接入，正常成功关闭仍保留其他工作簿；后端 XLSX 结构验证不跳过。用户确认账号为项目专用，可关闭该账号的人工 SAP 窗口。仍须真实维护验证后才能宣布全部上线。
- 19:10 完整熔断及定向 Excel 关闭版成功上线，目录 `20261202-190752-alv-watchdog`，DLL `AFD81C3D180380E7F1C684333D2CAF96F9D0926F583FEA37713796AC9F15D145`。随后用户截图证明旧 Excel 仍造成同名工作簿冲突，明确授权异常时结束所有 Excel，并先手动关闭现有窗口。最新候选已把恢复/维护 preflight/正常关闭超时兜底改为同 Windows 账号同 Session 全部 Excel 清零；其他账号/Session 不动，正常关闭成功不强杀。后续补丁尚须真实维护验证部署，不要把 19:10 证据用于该新 DLL。
- 扩大 Excel 清理范围的候选通过构建、133 后端测试、25 JS 测试和 Excel 正常/强制关闭模拟测试；19:15 管理员请求未确认，已取消且正式服务未停止。当前部署必须带 `-ConfirmMaintenance -ReleaseId alv-all-excel-20261202`，旧代号不再生效；本补丁未上线，以最新 result.json 和正式 DLL 哈希为准。
- 19:21 维护宿主提前退出导致探针通过但未收尾；19:37 使用 `tools/complete-validated-alv-deployment.ps1` 完成同候选发布及队列/监控恢复，无 SAP 重跑。该脚本限制原宿主不存在、30 分钟内完整证据、候选和未改动正式备份哈希匹配；遇到半部署不匹配会拒绝，不能当通用强制覆盖脚本。修复 PS5.1 JSON 数组额外包装问题，真实清单 14 路径检查通过；启动异常写 `logs/alv-completion-error.log`。部署脚本正常维护验证确实登录 SAP、查询工厂4011并导出，保存前退出；需向用户说明，避免误认业务任务启动。
- 无数据与失败必须区分：无数据跳过导出并在钉钉提示，不能把找不到 ALV 控件统一判为失败。
- 导出按组织归档；同组织、同周、同文件名有则合并更新、无则新增。合并键按卡片定义，不能全局复用。
- ZFI057 的物料来源、东台 800* 过滤、业务范围到工厂映射和六字段 Excel modify 键均为专用规则。
- ZFI057 发布成本月为 1/3/5/7/9/11 月；跨月从截止月份向前找到最近发布成本月，再按自然月拆分。S_KADAT 通常从 2 号起，但截止日为 1 号造成下限大于上限时，该段从 1 号起。
- 钉钉仅在发送时调用 ZFI_GET_DDID；OV_DDID 有值使用它，无值回退网页人员编号。

## 修改与发布流程

1. 阅读项目规则、功能说明书和相关 skill。
2. 搜索真实调用链与正式运行路径，不能只改页面或单个 VBS。
3. 小范围实现并补测试；运行目录变更先检查队列和进程。
4. 执行构建、单测、真实场景回归、导出/通知/数据库验证。
5. 更新功能说明书、README、反思和本交接文档。
6. 检查 git diff、敏感信息、未跟踪文件与运行目录差异。
7. 提交推送后核对默认分支、远端 SHA 与远端提交树。

## 常用验证

- Node：tests 下 node:test 用例
- Python：tools/schedule-admin/test_schedule_api.py
- C#：SapWebLauncher 构建与自测
- PowerShell：配置与启动脚本语法检查
- Git：diff --check、敏感信息扫描、ls-remote、ls-tree
- 真实回归：任务保存/编辑/删除、执行前提醒、SAP 登录、保存按钮、ALV 导出、共享目录、钉钉通知

## 跨电脑打包

- VBS 的唯一源码目录是 `网页启动登录/transactions/`；运行时和安装包中的 `transactions/` 都由这里生成，禁止维护多个分叉副本。
- 打包时按 `transaction-config.json` 校验所有 `automation=script` 卡片的 VBS。缺少脚本直接失败；`openOnly` 卡片不需要 VBS。
- 完整包必须包含前端、网关、`bin` 后端、随包 `.dotnet` 运行时、启动脚本、11 个可执行卡片 VBS、1 个 ALV 公共助手、定时任务集中管理、功能/运维/AI 文档和 `PACKAGE_MANIFEST.json`。
- ZIP 只用于程序迁移。目标电脑的 SAP 登录、DingTalk 密钥、证书、数据库和共享目录凭据必须单独配置或受控迁移。

## 排查原则

不要根据历史聊天猜测正式代码。先核对仓库 HEAD、正式目录、运行进程、数据库和 RUN ID。遇到“以前可以、现在不行”，优先比较进程启动时间、运行账号/会话、配置来源、部署版本和任务快照。修复必须定位根因，不能用成功提示掩盖 SAP 未保存、未导出或通知未发送。
