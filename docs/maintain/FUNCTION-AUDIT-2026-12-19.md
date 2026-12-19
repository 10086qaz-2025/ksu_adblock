# 功能盘点与审计边界（2026-12-19）

## 范围和状态定义

依据当时的工作区源码，包括尚未提交的修改；不是发布包或某个提交的保证。页面入口为 `webroot/index.html`，通过管理器的 `ksu.exec` 调用 shell，缺少支持 WebUI 的管理器时不能视为可用。以下“源码已审计”仅表示本次对相关界面入口和部分实现作静态核对，**不代表正确、安全或测试通过**；“隔离测试”仅指仓库存在相关测试文件，除非明确写明结果，否则不代表本次执行或通过；“未验证”指未在实际环境确认。一个功能可以同时有多种状态。

部分修复已在临时影子目录和模拟命令中运行针对性测试；逐项列出的测试文件不代表每项功能都已完整验证。没有进行 Android、root 管理器、真实设备或多模块联用实测。本文是源码审计记录，不是所有功能安全或正常工作的保证。

## 首页

| 实际功能 | 代码路径 | 状态和边界 |
|---|---|---|
| 显示规则数、拦截状态、最近更新时间；启用/关闭拦截和每日更新 | `webroot/index.html`（`tab-home`、`refresh`、`tEn`、`tAuto`）；`scripts/adblock.sh` | 源码已审计入口；实际挂载、DNS 缓存和定时更新未在 Android 验证。规则域名数量不是已拦截请求数量。 |
| 下载最新规则（全量/快速）、重新生成、立即生效、自检、修复、回滚 | `webroot/index.html`（`runUpdate`、`bReb`、`bMount`、`bVerify`、`bRepair`、`bRoll`）；`scripts/adblock.sh`、`scripts/verify.sh` | 自检仅核对可观察的文件内容与状态，不能证明 DNS 或广告实际拦截；探针不再覆盖固定名称文件。下载、重建、回滚和挂载不是同一操作，暂停或禁用时可能推迟生效；失败或超时不能当作成功。隔离测试不能代替真机验证。 |
| 定时暂停、提前恢复及自定义时长 | `webroot/index.html`（`bSuspend`）；`scripts/adblock.sh`（`suspend`、`unsuspend`）、`scripts/fgwatch.sh`、`scripts/guard.sh` | 源码已审计入口和当前未提交差异；与前台排除/恢复并发有关，恢复结果可能未知或部分生效。隔离测试 `tests/test_resume_conflicts.py` 不能代替真机验证；Android 未验证。 |
| 反馈报告：生成文件或尝试分享 | `webroot/index.html`（`genReport`）；`scripts/report.sh` | 源码已审计入口及当前差异；报告不附规则网址、名单内容及原始日志，但仍包含设备和状态信息，分享前人工检查；分享界面被调起不等于成功分享。隔离测试 `tests/test_report_privacy.py` 不能代替真机验证。 |
| 拦截/跳过统计、历史柱状图、重置 | `webroot/index.html`（`statCard`）；`scripts/stats.sh` | 源码已审计统计实现；不是完整或可靠的真实拦截数，且有并发问题，详见风险。Android 未验证。 |
| 省电档位、自定义后台频率、恢复默认 | `webroot/index.html`（`pwCard`）；`scripts/power.sh`、`scripts/powerlib.sh` | 新版保存配置先写临时文件；仅向身份及 USR1 处理器均可验证的进程尝试通知，检查和发信号并非原子。目标系统须支持 `mv -T`；实际耗电、调度和 ROM 差异未验证。 |
| 规则组合：轻量、均衡、强力、按品牌系统广告、恢复默认 | `webroot/index.html`（`PRESETS`、`applyPreset`、`applyBrand`）；`scripts/adblock.sh` | 源码已审计入口及当前未提交差异；源开关保存与下载/生效是不同阶段，失败可能留下部分配置。隔离测试 `tests/test_preset_rollback_ui.js`、`tests/test_brand_apply_failure.js` 不能代替真机验证。 |
| 页面主题黑白/极光，明暗跟随系统 | `webroot/index.html`（`skinMenu`） | 源码已审计界面入口；不同 WebView 显示未验证。 |

## 规则

| 实际功能 | 代码路径 | 状态和边界 |
|---|---|---|
| 展开规则源、查看说明、启停/删除自定义源、测试下载线路 | `webroot/index.html`（`loadSources`、`srcToggle`、`bProbe`）；`scripts/adblock.sh` | 源清单缺失时保留旧配置和缓存、拒绝修改清单；未能确认归属的孤儿缓存保留，可能占用空间。源可用性及设备网络未验证。启用安装校验类源可能影响 APK 安装。 |
| 输入名称及 HTTPS 链接添加自定义规则源 | `webroot/index.html`（`cAdd`）；`scripts/adblock.sh` | 源码已审计入口；下载失败不等于配置未保存。隔离测试 `tests/test_download_failure.py` 不能代替真机验证。 |
| 扫描其他模块、导入扫描到的规则、清空导入 | `webroot/index.html`（`impCard`）；`scripts/import.sh` | 导入的是当时的规则副本，不会自动跟随其他模块更新；外部模块格式和真实设备共存未验证。导入时来源变化仅能做有限检查，并发导入与清除仍可能竞争。 |
| 检查域名 | `webroot/index.html`（`bChk`）；`scripts/adblock.sh`（`check`） | 源码已审计入口；规则查询不等于对所有 App 的真实 DNS 或网络行为测试。 |

## 应用

| 实际功能 | 代码路径 | 状态和边界 |
|---|---|---|
| 应用广告监控/自动学习：选应用、保存并扫描、重扫、高置信自动拦截；候选查看、批量拦截、撤销 | `webroot/index.html`（`monCard`）；`scripts/learn.sh`、`scripts/appwatch.sh` | 扫描安装包及应用数据目录中的部分文件而非抓包；数据可能涉及隐私，分类不代表实际访问或确定为广告，误判与遗漏均可能发生。清理修复有隔离测试；Android 未验证。 |
| 开屏跳过：李跳跳规则导入（URL/文本/文件）、管理规则、安装/卸载无障碍组件、开关与点击记录；手势兜底及应用选择 | `webroot/index.html`（`skipCard`、`jtjBox`）；`scripts/skiprules.sh`、`scripts/skipapk.sh`、`scripts/skip.sh`、`scripts/fgwatch.sh`；`dev/` 中无障碍组件源码 | 源码已审计入口和规则脚本；兼容范围有限，见风险。隔离测试 `tests/test_litiaotiao_import.js`、`tests/test_apk_install_ui.js` 不能代替真机验证；安装、无障碍和实际点击未在 Android 验证。 |
| 开屏广告缓存锁定：开关、规则列表、全部锁定、扫描候选 | `webroot/index.html`（`spCard`）；`scripts/splash.sh` | 源码已审计入口和当前差异；文件系统能力、数据安全和升级卸载后的恢复需实机核对；旧登记不能安全确认时保留。隔离测试 `tests/test_splash_safety.py` 不能代替真机验证。 |
| 实时域名观察：启动、停止、清空及观察结果拉黑 | `webroot/index.html`（`obCard`）；`scripts/observe.sh`、`scripts/adblock.sh` | 源码已审计入口；观察到的域名不一定是广告，界面提示看不到加密 DNS 和已被拦截的请求；Android 未验证。 |
| 系统广告开关、小米 XSOF 禁用/恢复/清库、组件上传防火墙启停 | `webroot/index.html`（`sysCard`）；`scripts/system.sh`、`scripts/firewall.sh` | 源码已审计入口；厂商/版本支持、持久状态和恢复未在 Android 验证。XSOF 禁用会影响反诈功能；防火墙同形规则删除风险见下。隔离测试 `tests/test_system_restore_safety.py`、`tests/test_firewall_restore_safety.py` 不能代替真机验证。 |
| 本地广告路径锁定：开关、列表、排除包名 | `webroot/index.html`（`plCard`）；`scripts/pathlock.sh`、`rules/pathlock.txt`、`rules/pathlock.exclude.txt` | 源码已审计入口及当前差异；对空路径的保护和解锁能力依赖文件系统；排除配置不应被误认为已自动恢复既有锁。隔离测试 `tests/test_pathlock_safety.py`、`tests/test_pathlock_exclusions.py` 不能代替真机验证。 |
| 排除应用：搜索、勾选、保存 | `webroot/index.html`（`appsCard`）；`scripts/fgwatch.sh`、`scripts/adblock.sh` | 源码已审计入口；是前台事件驱动的**全局**暂停，不是逐应用隔离，详见风险；Android 未验证。 |

## 名单

| 实际功能 | 代码路径 | 状态和边界 |
|---|---|---|
| 编辑并保存白名单 | `webroot/index.html`（`sWl`、`saveList`）；`scripts/adblock.sh`、`scripts/whitelist_txn.sh`；`rules/whitelist.default` | 读取失败不允许保存；多文件保存先备份并留持久事务标记，中断后阻止规则重建并保留现场，仍需人工核查。旧页面冲突、非参与者写入与断电持久性未解决；操作前请备份。 |
| 编辑并保存自定义黑名单 | `webroot/index.html`（`sBl`、`saveList`）；`scripts/blacklist.sh` | 全量保存检查读取基线，追加与生成规则共用锁；过大输入拒绝保存。非参与者仍可能并发修改；重建、挂载及实际网络行为未在 Android 验证。 |

## 后台、安装与卸载

| 实际功能 | 代码路径 | 状态和边界 |
|---|---|---|
| 开机初始化与后台守护：挂载、定期更新、守护/前台监控、学习、统计，以及按已保存开关延迟执行路径锁等 | `post-fs-data.sh`、`service.sh`、`scripts/guard.sh`、`scripts/fgwatch.sh`、`scripts/appwatch.sh`、`scripts/stats.sh`、`scripts/spawn.sh` | 源码已审计入口及部分当前差异；进程存活、锁竞争、重启与多模块协作未实机验证。隔离测试 `tests/test_boot_lock_race.py` 不能代替真机验证。 |
| 模块安装/升级及模块管理器操作按钮 | `customize.sh`、`action.sh`、`module.prop`、`pack.py` | 源码已定位入口；未安装或升级验证，不保证所有管理器和 Android 版本兼容。 |
| 卸载时停止相应标记并尝试恢复防火墙、路径锁等；保留失败记录 | `uninstall.sh`、`scripts/firewall.sh`、`scripts/pathlock.sh`、`scripts/splash.sh` | 源码已审计入口及当前差异；恢复可能失败，不能承诺卸载后所有状态还原。系统广告/XSOF 状态界面提示需先分别恢复。隔离测试 `tests/test_uninstall_safety.py` 不能代替真机验证。 |
| 夸克相关恢复辅助 | `scripts/unlock-quark.sh`、`scripts/splash.sh` | 源码已审计当前差异：只尝试处理可确认归属的 splash 记录，对归属不明的 pathlock/旧记录保留并要求人工核查。隔离测试 `tests/test_unlock_quark_safety.py` 不能代替真机验证；Android 未验证。 |

## 现存重点风险与核查建议

1. **hosts 未知挂载归属**：旧版本会强制逐层卸载 hosts，可能影响其他模块。用户选择保护共存后，本次测试版遇到无法确认的 hosts/目录挂载会拒绝自动卸载或重挂；因此包括本模块自身挂载在内，也可能无法关闭、暂停、更新生效或回滚。挂载表检查与实际 mount 不是原子操作，无法排除其他 root 模块并发变化；真机多模块和命名空间未验证。
2. **防火墙同形规则归属**：旧实现无法证明同形 OUTPUT 规则的所有权，关闭或卸载可能删除其他模块的规则。本次测试版按用户选择冻结启停、重装与清除，已有规则和备份保留，状态显示未知；旧守护进程需重启后才会退出，不能声称存量规则已恢复。
3. **统计含义和并发**：`scripts/stats.sh` 统计的是 OUTPUT 中匹配回环 `127.0.0.1`、TCP SYN、80/443 的计数，无法覆盖所有 hosts 拦截请求，也可能计入无关的同形本地连接；规则计数与广告数量都不是它。v3.9.117 测试版已避免读取失败冒充零、并在重置前验证基线；但 `harvest` 的读取、last 更新与累加没有整体互斥，临时文件和单文件原子替换不能避免并发覆盖、漏算或重复累计；`skipadd`/重置亦可能竞争，多文件断电事务仍未解决。界面仅提示参考计数。
4. **李跳跳兼容有限**：UI 提供李跳跳导入，不意味着完整实现其规则语义。`scripts/skiprules.sh` 的 shell 解析只接受本模块 `包名|关键词` 格式；其他格式由页面转换，复杂条件、选择器等能否保留取决于转换支持，需逐规则核对，不能承诺通用兼容。兜底手势与其他自动点击同时开启可能重复点击。
5. **前台排除全局生效**：`scripts/fgwatch.sh` 据前台事件调用 `adblock.sh pause/resume`，改变全局 hosts；排除应用在前台时其他应用也可能不受拦截。分屏、后台运行、事件丢失和恢复竞态都会影响效果，不是按 UID 隔离。
6. **尚无 Android 实测**：安装/升级、SELinux、挂载、iptables、无障碍、ROM/管理器兼容、电量和卸载恢复均未在真实设备验证。先在可恢复的测试设备上备份并逐项验证；涉及其他模块、系统设置或文件锁的操作尤其需要确认恢复路径。
7. **旧路径锁恢复的对象归属**：`pathlock_done.txt` 旧记录只有路径，没有可证明是原对象的 inode 和原权限；直接解锁可能影响后来由其他程序设置的锁或权限。夸克辅助脚本已停止处理这类未知记录，但通用路径锁恢复仍需专门整改，不应把现有记录当作已证明归属。
8. **文件锁和前台状态竞态**：splash 的 inode 核对、路径操作以及手势兜底的前台检查、点击不是内核原子操作；并发替换或事件延迟时仍有风险。异常退出可能留下保守锁目录，需核查后处理。
9. **后台进程身份**：省电设置的通知路径增加了身份及信号处理器检查，但检查与发信号仍非原子；其他路径的 `guard.sh ensure` / 版本迁移仍可能按不充分的 PID 信息停止进程，尚未彻底解决。软重启与守护多实例也未实机验证。
10. **导入来源竞争**：新版在导入前后核对规则数量并保护旧副本，但来源在两次读取之间发生等数量替换时仍可能无法发现；导入与清空等并发操作也没有完整事务或全局互斥。
11. **白名单事务**：保存前备份四个文件并记录未完成事务，持锁的初始化、保存和规则生成遇到标记会拒绝继续，避免把混合状态当成完整数据；失败需人工核查，尚无自动恢复。非参与者写入、多个过期页面相互覆盖、突然断电的持久性和 Android 工具兼容性仍不能保证，操作前请备份。
12. **后台恢复和更新重试**：规则自愈最多每开机周期尝试一次，失败后保留尝试标记，未必会自动重试。自动更新在本次测试版中失败后至少退避一小时；异步启动不代表任务实际执行，预约锁残留或系统不支持 `mv -T` 可能阻止本次开机自动更新，应检查日志。为避免 32 位 shell 算术溢出，时间戳超过 2147483647 时自动调度会暂停，需在 2038 年前改进。
13. **线路偏好并发**：测速及保留的线路偏好写入函数均使用独立临时文件和单文件替换；当前源码没有调用后者，不能据此声称下载成功会更新偏好。测速主进程正常收到终止信号会尝试通知工作进程，但信号、进程退出和最终替换仍非原子。并发时仍可能后写覆盖前写，异常退出可能保留临时目录；目标 Android 的 `mv -T` 支持尚未验证。
14. **系统安全域名与联网误伤**：新安装不再默认开启 XSOF 和系统监控/反诈域名源，也不预置四条强制项；已有用户的开关及强制名单保持原样。主动启用、其他来源或已有强制项仍可能拦截同一域名，影响反诈、系统服务或应用联网；不能声称客户的具体故障原因已确认。
15. **缓存锁并非无障碍替代品**：即使自动补锁关闭，手动锁定和添加候选仍会立即尝试执行；单项操作按包处理多条规则。锁空路径也可能影响正常功能，实际广告效果和恢复在 Android 未验证。

## 本次回归记录

- 临时路径与模拟命令下，v3.9.123 测试版 Python 测试 274 项通过；网页逻辑及此前 Java 纯逻辑测试另行验证。这些测试不是 Android 真机证明。
- 检查覆盖已知互斥、清理、状态回报和兼容边界，并不证明不存在其他缺陷。尤其多模块挂载、防火墙、厂商服务、SELinux 和无障碍节点需要在可恢复的真实设备上验证。
