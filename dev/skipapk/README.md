# 净网开屏组件源码

此目录保存 `bin/skip/ksu-skip.apk` 对应的源码及资源，不进入模块 ZIP。
版本号在 `AndroidManifest.xml` 中；替换 APK 时还须同步提高
`scripts/skipapk.sh` 的 `APKVER`，否则已安装的组件不会升级。

构建需要 Android SDK 的 android.jar、aapt、d8、APK 对齐工具及发布签名密钥。
先编译资源和 Java，再用 d8 生成 classes.dex、打包 APK、对齐 resources.arsc，
最后使用原发布证书签名。不要将签名密钥或口令提交到仓库。发布前须核对
APK versionCode、证书指纹，以及 resources.arsc 未压缩且四字节对齐。

`tests/SkipServiceSafetyTest.java` 仅测试文字匹配，不替代无障碍节点树或真机测试。
