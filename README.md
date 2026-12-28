# 净网 · 去广告

KernelSU / Magisk / APatch 通用模块。**纯 hosts 方案**，不装 VPN、不占 53 端口、不常驻 DNS 服务，
装好即用，随时可关。

> 当前版本见 `module.prop`。功能对照见 [docs/maintain/features.md](docs/maintain/features.md)，
> 与 v2.5 的差异见 [docs/maintain/V25-PARITY.md](docs/maintain/V25-PARITY.md)，
> 与其他参考模块的对照见 [docs/maintain/REF-PARITY.md](docs/maintain/REF-PARITY.md)。

---

## 它做什么

| 能力 | 说明 |
|---|---|
| **域名拦截** | 合并去重多个规则源写入 `hosts`；内置基础规则可离线使用，完整规则需下载 |
| **开屏广告跳过** | 可选无障碍组件，或由 `logcat` 事件驱动的 `uiautomator` 兜底识别按钮；不执行盲坐标点击 |
| **缓存锁定** | `chattr +i` 锁死开屏素材目录，App 写不进、删不掉 |
| **路径锁定** | 仅尝试锁定可安全验证的空文件和空目录，非空路径不会清空；实际覆盖取决于设备和应用 |
| **系统广告与隐私组件** | 小米系统广告设置及统计组件；小米 XSOF 涉诈检测组件另行管理，停用可能影响反诈预警。XSOF 和反诈相关域名源在新安装默认关闭；旧用户状态保留，手动启用仍可能影响功能或联网 |
| **组件上传拦截** | 由于旧防火墙规则归属无法可靠确认，自动添加和清除暂时冻结，原规则及备份保留 |
| **应用广告监控** | 翻安装包和缓存找广告域名，可批量学习拦截 |
| **实时域名观察** | 抓 DNS/TLS SNI，看某个 App 到底连了哪些域名 |

## 为什么选它

- **零常驻服务**：不占端口、不开 VPN、不跑 Go 二进制。默认状态只有两个 60 秒的 shell 循环，每分钟约几十毫秒 CPU
- **保守处理未知归属**：无法确认 hosts 挂载或旧防火墙规则归属时不自动清除；旧路径锁的恢复存在风险，不保证卸载后全部状态自动还原
- **规则可回滚**：提供上次规则备份；后续更新仍可能重新生成规则
- **所有操作先确认**：改规则、改开关、加源都要你点一次确认，不静默改东西
- **可离线**：内置基础规则；完整去广告规则需要联网下载

---

## 三步开始

1. **刷入模块**，重启手机
2. **打开 WebUI**（KernelSU / APatch 从管理器打开；Magisk 需兼容 `ksu.exec` 的 WebUI 宿主）
3. 首页点 **「下载最新规则」**，等日志出现 `DONE`（约 1~3 分钟），再点 **「一键自检」** 确认 9 项全绿

> 首次安装只有内置的 191 条基础规则。拉完规则后约 17 万条。
> 升级时会触发一次后台重建，**重启后等几十秒规则数才稳定**，属正常现象。

---

## 界面

四个页签，共 20 张功能卡片、56 个操作按钮。

### 首页

- **拦截统计**：累计 / 今日 / 7 天柱状图，显示实际历史天数
- **规则组合**：轻量 / 均衡 / 强力 / 系统广告（按品牌）/ 恢复默认，一键切一组源；另有**低检测模式**（不挂载 hosts，域名拦截停用，规则与名单保留）
- **规则来源**：28 个源逐个开关，改动立即重新生成
- **临时暂停**：给检测挂载的银行/游戏用，支持 0.1 分钟到 12 小时，到点自动恢复
- **一键自检**：检查挂载、规则抽样、能力与状态；不等于真实网络和广告拦截实测
- **一键修复**：只处理能验证结果的确定故障，修完自动回读确认
- **一键反馈**：生成有限脱敏报告；分享前仍需检查设备信息和潜在隐私内容

### 规则

- 自定义规则订阅（HTTPS 链接，和内置源同等对待）
- 从其他模块导入规则（扫已装模块的 hosts，区分「已卸载·残留」）
- 测试域名（检查模块规则文件，不代表实际 DNS 或网络拦截结果）
- 测试下载线路（并行测镜像，记住最快的几条）

### 应用

- 应用广告监控（扫描 + 批量拦截 + 撤销上一步）
- 开屏广告自动跳过（按 App 选择 + 自定义规则）
- 开屏缓存锁定 / 实时域名观察 / 系统广告与隐私组件 / 本地路径锁定 / 组件上传拦截
- 排除的应用（前台命中时临时暂停全局 hosts 拦截，不是逐应用隔离）

### 名单

- 白名单（普通规则按默认/手动层处理；强制项只对明确手动添加的例外让位）
- 黑名单（参与规则合并，最终结果仍受白名单、强制项和实际挂载状态影响）

---

## 安全设计

| 机制 | 作用 |
|---|---|
| **双层白名单** | 手动层（你加的）+ 默认层（模块自带 212 条 + 厂商放行清单 33 条，含 FCM 推送、支付、应用商店、系统服务） |
| **安装校验例外** | 尝试从生成结果中排除若干安装校验域名；其他来源或实际设备状态仍需核查 |
| **规则骤减护栏** | 单源新数据比旧数据少 80% 且超 1000 条就拒绝（防上游返回错误页） |
| **防火墙保护** | 未知归属的历史规则保留，自动增删与切换暂时冻结 |
| **写入保护** | 部分数据使用临时文件或事务标记；异常锁、并发和突然断电仍可能需要人工恢复 |
| **一致性校验** | 打包时检查脚本语法、重复 id、文件权限、压缩方式 |

---

## 已知限制

**hosts 方案的硬边界，不是 bug：**

- **同域广告拦不到**：微信公众号文末广告与正文共用 `mp.weixin.qq.com`，广告图与正文图同在 `mmbiz.qpic.cn`。硬拦只会让文章打不开。这类需要 Xposed 模块
- **自有 API 的广告**：App 把广告和内容放在同一个接口里返回，DNS 层无法区分
- **加密 DNS 会绕过**：DoH / DoT / HTTPDNS 不走系统解析。可在规则里开「加密 DNS 绕过」源
- **IPv6 部分场景**：`hosts` 对走 IPv6 字面量的连接可能不生效
- **检测挂载的 App**：部分银行 / 游戏反作弊看到 `/proc/mounts` 里的 bind 会拒绝启动。用「临时暂停」顶一下
- **规则太多会拖慢解析**：建议总量 15 万条以内

---

## 目录结构

```
module.prop           模块信息
customize.sh          安装脚本（升级时按 BUILDREV 决定是否离线重建）
service.sh            开机脚本（挂载 hosts、按需拉起后台动作）
post-fs-data.sh       早期挂载钩子
action.sh             管理器「操作」按钮入口
uninstall.sh          卸载：停后台、解锁路径/缓存、卸自有 hosts；需框架的恢复项写入计划，开机后由 uninstall_restore.sh 继续

scripts/
  adblock.sh          核心：规则合并/去重/截断、挂载、更新、暂停、白名单、自定义源  (34 命令)
  guard.sh            守护：按需拉起各进程、每日自动更新、挂载看门狗
  fgwatch.sh          前台监听（logcat 事件驱动，替代轮询）
  firewall.sh         组件上传拦截（自动规则变更冻结，保留原规则和备份）
  system.sh           小米系统广告设置 / 统计组件 / 小米 XSOF 涉诈检测组件
  splash.sh           开屏广告缓存锁定
  pathlock.sh         本地广告路径锁定
  observe.sh          实时域名观察
  learn.sh            应用广告监控与学习
  skip.sh             开屏广告自动跳过
  stats.sh            拦截统计
  import.sh           从其他模块导入规则
  report.sh           反馈报告生成
  appnames.sh         应用名解析
  spawn.sh            进程派生工具
  verify.sh           一键自检
  unlock-quark.sh     夸克专项解锁

rules/                19 个规则与配置默认值
webroot/index.html    WebUI（单文件，无外部依赖）
bin/*/xguard-monitor  开屏检测辅助（可选）
```

## 数据目录

一切运行数据在 `/data/adb/ksu_adblock/`，卸载时整个删除。

| 文件 | 内容 |
|---|---|
| `hosts.full` | 完整规则副本（暂停/恢复直接切换） |
| `whitelist.txt` / `blacklist.txt` | 你的名单 |
| `whitelist.manual.txt` | 在界面里**明确加过**的强制域名（只让这些放行强制拦截） |
| `sources.conf` | 规则源配置（含自定义源） |
| `lists/*.txt` | 各源下载缓存 |
| `stats/` | 统计（total / days.log / skips） |
| `pathlock.trash/` / `splash.trash/` | 锁定前移走的文件，保留 7 天 |
| `install.log` | 安装日志（装不上时看这个） |

## 开发者

```bash
# 打包（会顺手校验语法、权限、重复 id，并生成 .sha256）
python3 /root/workspace/_tmp_scripts/pack.py v3.9.83 158

# 回归（6 组，共 272 项）
reg_custom.sh   77 项   D=/tmp/sesswork/F
reg_install.sh  27 项   需解包 v3.9.22 到 /tmp/sesswork/v22x
reg_system.sh   50 项   STUBDIR=/tmp/sesswork/stub
reg_daemon.sh   25 项   SHIM=/tmp/shim
reg_splash.sh   40 项
ui_harness.js   55 项   node ui_harness.js /tmp/sesswork/U
```

**源码里几个必须知道的坑：**

- 手机上的 `sh` 是 mksh，`${x#pat}` 里带 `|` **必须加引号**，否则被当成「或」
- 一律不能用 `awk` 的 `rand()`：busybox 版 `srand()` 不随机，管道任一环失败会静默变空
- `grep` 不支持 `\s`（GNU 扩展），要用 `[[:space:]]`
- `while ... | read` 会让变量丢失（子 shell），必须用重定向

## 来源与致谢

以 **去广告 v2.5**（BaiLin）为基底整合优化，代码按本模块结构重写，未整包移植。

| 来源 | 借鉴内容（代码注释、规则文件头可查） |
|---|---|
| **去广告 v2.5**（BaiLin） | 整体架构：hosts 合并/去重/截断、fgwatch、guard、learn、stats、skip、pause/resume 语义 |
| **XGuard v0.9.5**（Xuan / 惜故里丶） | `rules/splash_domains.txt`、`rules/baseline.list`、下载镜像链与 `good_hosts`、`status-desc` |
| **隐私护盾 v1.7**（明月清心） | `scripts/firewall.sh`：端口模式、共享 UID 保护、appops 备份还原 |
| **去广告特别版**（阿灵，源作者 10007） | `rules/monitor.txt`、`rules/gov.txt` |
| **XSOF Free v4.3.1**（dsh） | `rules/xsof.txt`、组件禁用清单 |
| **coolapk10007 / 10007 规则** | `ling10007` / `ling10007_reward` 源，`rules/ling10007_except.txt` 例外表 |
| 规则源 | AdAway、StevenBlack、anti-AD、GOODBYEADS、AdRules、Hagezi、1Hosts、AdGuard DNS、Peter Lowe、AWAvenue |

`rules/pathlock.*` 为长期积累，未标注具体来源；若你知道原始出处请告知补充。

以上作者与项目版权归各自所有。

## 许可

仅限个人学习与使用。拦截可能导致个别 App 功能异常、登录失败或支付失败，**风险自负**。
本模块不收集、不上传任何数据；唯一联网行为是下载规则源。
