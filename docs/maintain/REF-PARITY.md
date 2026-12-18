# 与全部参考模块的功能对照（v3.9.64）

对照对象：v2.5（基线）· XGuard 0.9.5 / 0.9.1 / 0.8.7 · ads289 + 特别版1108 ·
本地广告拦截 v1.1 · 隐护盾 v1.4 / v1.7 · XSOF-Free v4.3.1 · NFGuard v1.2.0 · AdGuard Home

图例：✅ 有（可能更强） · 🆕 本版补回 · ⚠️ 有差异 · ❌ 不做（附原因）

## 一、XGuard 0.9.5（18 个 action）

| XGuard | 本模块对应 | 状态 |
|---|---|---|
| activity 实时域名观察 | observe.sh + 实时域名观察卡 | ✅ |
| allow 放行 add/remove/list | 白名单 + wl_save | ✅ |
| app_allowlist 应用白名单 | 排除的应用 | ⚠️ 前台触发全局暂停，不是逐应用隔离 |
| autoupdate 后台自动更新 | auto_update + 每日更新 | ✅ |
| block 自定义拦截 add/remove/list | 自定义黑名单 | ✅ |
| discover 扫开屏缓存候选 | splash.sh 扫描新增候选 | ✅ |
| guard HTTPDNS **IP** 拦截 | 仅域名层 httpdns 规则源 | ⚠️ 不做 IP 层（易误伤） |
| hits 开屏规则命中统计 | 无 | ❌ 见下「未做项」 |
| query 域名查询 | check | ✅ |
| recovery pause/resume | suspend / unsuspend（支持小数分钟） | ✅ 更强 |
| recovery rollback | 恢复上次规则 | ✅ |
| recovery undo 操作撤销 | 🆕 `learn.sh undo` + 撤销上一步按钮 | 🆕 |
| recovery check/repair 体检+修复 | verify（体检）｜🆕 `adblock.sh repair` | 🆕 |
| relock 撤销单独解锁 | splash/pathlock 的解锁与重新锁定 | ✅ |
| rules 开屏规则列表 | splash list | ✅ |
| set 高级设置 | firewall.conf / cap / 界面分散 | ⚠️ 无统一入口 |
| sources 规则源 | sources / source_set | ✅ |
| stats 拦截统计 | stats.sh + 7 天柱状图 | ⚠️ 回环 TCP 连接的近似统计，非完整拦截次数 |
| test 验证生效 | verify.sh 一键自检（11 项） | ✅ 更强 |
| unlock 单独解锁/临时全解 | suspend（全解）+ splash unlock | ✅ |
| update 立即更新 | update 全量/快速 | ✅ |
| 安全模式（引擎起不来回退） | 无 | ❌ 架构不同（无独立发动机进程） |
| 命中环图 / 近12分钟分布 / 命中域名排行 | 7 天柱状图 | ⚠️ 图表维度更少 |
| 源缓存回滚（规则更新差异） | 仅整份回滚 | ⚠️ 无按源回滚 |
| GKD 无障碍规则服务 | 无 | ❌ 与内置「开屏自动跳过」抢无障碍，二选一 |

## 二、ads289 / 特别版1108（54 个功能脚本）

| ads289 | 本模块 | 状态 |
|---|---|---|
| ad 域名拦截 | hosts 合并 + 挂载 | ✅ |
| ad_reward 保留激励广告 | ling10007_reward 源 | ✅ |
| ads_monitor 广告监控 | learn.sh 应用广告监控 | ⚠️ 实现不同：后者扫描 APK 与缓存域名，不等于文件实时监视 |
| chattr_file 文件锁定 | splash/pathlock 的 chattr +i | ✅ |
| disable_app 禁用应用 | system.sh（pm disable-user） | ✅ |
| iptables 规则 | firewall.sh | ✅ 端口模式更稳 |
| kill_Analysis 禁用统计 | analytics_off / miui_off | ✅ |
| killpangle 穿山甲专项 | awavenue 源覆盖 | ⚠️ 无专项脚本 |
| mount_hosts 挂载 | bind + overlay 兜底 | ✅ |
| protect_information 隐私 | XSOF + 监控上报域名 | ✅ |
| check_disappear_host | verify.sh 挂载检查 | ✅ |
| sqlite_clean_up 数据库清理 | 无 | ❌ 会改应用数据，风险高 |
| webview_clean 卸载其他 WebView | 无 | ❌ 会卸载系统组件，不宜直接移植 |
| network_limit 限速 | 无 | ❌ 上游已弃用 |
| 20+ 应用专项修复（QQ/微信/淘宝/B站/知乎…） | 白名单默认清单 + 用户自加 | ⚠️ 无逐应用脚本 |

## 三、其他模块

| 模块 | 关键能力 | 本模块 | 状态 |
|---|---|---|---|
| 本地广告拦截 v1.1 | 本地广告目录锁定 / 自定义路径 / 解锁 | pathlock.sh 仅尝试锁定安全验证的空路径 | ⚠️ 保守策略降低覆盖率，旧锁恢复待验证 |
| 隐护盾 v1.7 | 组件上传拦截 · 共享 UID 保护 · 端口/全拦模式 · 备份恢复 | firewall.sh（同样有 UID 保护与 appops 备份） | ✅ |
| XSOF-Free v4.3.1 | 禁用涉诈组件 · 拦上报域名 · 清行为库 | system.sh + xsof 源 + 清空行为库 | ✅ |
| NFGuard v1.2.0 | NFQUEUE 内核级解析 SNI/Host | 无 | ❌ 需内核模块+常驻进程，风险高 |
| AdGuard Home | 本地 DNS 服务器 | 无 | ❌ 需常驻 DNS+端口占用 |

## 四、本版（v3.9.64）新增

1. `adblock.sh repair` + 界面「一键修复」：自动处理 hosts 未挂载、规则副本为空、
   守护未运行、被系统恢复的系统广告开关、残留锁文件
2. `learn.sh undo` + 界面「撤销上一步操作」：回退最近一次「拦截/撤销」
3. 上一版补回：批量拦截 ×3、下载线路测速、恢复默认预设

## 五、明确不做的 6 项（及原因）

| 项 | 原因 |
|---|---|
| HTTPDNS IP 拦截 | 按 IP 拦会误伤同 IP 的正常服务，域名层已够 |
| NFQUEUE | 需内核支持与常驻进程，与「无侵入、可随时关闭」冲突 |
| 本地 DNS 服务器 | 占用 53 端口，影响其他 VPN/私人 DNS |
| GKD 无障碍 | 与内置开屏跳过抢无障碍服务，只能留一个 |
| sqlite/webview 清理 | 直接改/删应用数据，翻车难恢复 |
| 安全模式 | 本模块无独立发动机进程，没有"启动失败"这个状态 |

## 六、回归

custom 77 · install 25 · system 50 · daemon 25 · splash 40 · ui 55 —— 全 0 失败
