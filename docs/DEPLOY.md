# 官网页 + 自动更新清单

这两个文件**不进模块包**（`pack.py` 已排除 `site/` 目录），是给你发布用的。

## 怎么用

### 1. 建仓库 + 开 GitHub Pages

把仓库推上去后，进 **Settings → Pages**：
- Source 选 `Deploy from a branch`
- Branch 选 `main`，目录选 `/site`

过一分钟就能访问 `https://<你的用户名>.github.io/<仓库名>/`
（自定义域名就在同一页填）。

### 2. 让「检查更新」生效

先改两处占位符：

**`module.prop`**
```ini
updateJson=https://raw.githubusercontent.com/<你的用户名>/<仓库名>/main/site/update.json
```

**`site/update.json`**
```json
{
  "version": "v3.9.84",
  "versionCode": 159,
  "zipUrl": "https://raw.githubusercontent.com/<你的用户名>/<仓库名>/main/净网去广告-v3.9.84.zip",
  "changelog": "https://raw.githubusercontent.com/<你的用户名>/<仓库名>/main/docs/CHANGELOG.md"
}
```

`zipUrl` 指向的 zip 要一起传到仓库根目录（或 Releases，用 Release 直链更稳）。

### 3. 以后每次发版改三行

| 文件 | 改什么 |
|---|---|
| `module.prop` | `version` / `versionCode` |
| `site/update.json` | `version` / `versionCode` / `zipUrl` |

`versionCode` 比用户装的大，KernelSU 模块页就会出现「更新」按钮。

## 国内网络说明

`raw.githubusercontent.com` 在国内经常连不上，有三个方案：

| 方案 | 地址写法 | 说明 |
|---|---|---|
| raw（默认） | `raw.githubusercontent.com/...` | 最简单，但可能被墙 |
| jsDelivr | `cdn.jsdelivr.net/gh/用户/仓库@main/site/update.json` | 国内可直连，**推荐** |
| 自建 | `你的域名/update.json` | 最稳，需服务器 |

换 jsDelivr 时注意：`@main` 是分支名，文件更新后 CDN 可能有几分钟缓存。

## 页面里要改的地方

`index.html` 里有两处占位：

1. 顶部「下载最新版」按钮 → `href="https://github.com/"` 改成你的 Releases 页
2. 如果改了版本号，页头徽章里的 `v3.9.84` 同步改

其余数字（76761 / 28 / 3558 / 205）都是从源码实测的真实值，改动功能后记得回来更新。
