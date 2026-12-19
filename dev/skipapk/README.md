# 净网开屏组件源码

此目录保存开屏组件源码及资源，不进入模块 ZIP。当前规则读取修复是待验证的源码改动，
**尚未编译进 `bin/skip/ksu-skip.apk`**；包内 APK 仍为原签名旧版本。
版本号在 `AndroidManifest.xml` 中；替换 APK 时还须同步提高
`scripts/skipapk.sh` 的 `APKVER`，否则已安装的组件不会升级。

构建需要 Android SDK 的 android.jar、aapt、d8、APK 对齐工具及发布签名密钥。
先编译资源和 Java，再用 d8 生成 classes.dex、打包 APK、对齐 resources.arsc，
最后使用原发布证书签名。不要将签名密钥或口令提交到仓库。发布前须核对
APK versionCode、证书指纹，以及 resources.arsc 未压缩且四字节对齐。

`tests/SkipServiceSafetyTest.java` 仅测试文字匹配，不替代无障碍节点树或真机测试。
规则读取改动还需覆盖打开、中途读取、关闭失败及并发替换等故障注入，并在 Android 真机验证。
签名不一致时不能覆盖安装；如需手动卸载重装，先经用户确认并备份，卸载可能清除组件数据和无障碍授权。
