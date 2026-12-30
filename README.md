# CarPlayDate

CarPlay 状态栏自定义插件，基于对 Airaw 1.6.7 的完整逆向重写（70 个 hook，对照 iOS 16.4.1 系统头文件）。

- 手绘日期 / 天气 / 电量图标，支持 X / Y 偏移调节，随状态栏方向自动切换
- 可隐藏 CarPlay 原生状态栏控件
- 1.0.12 新增「去除 CarPlay 启动界面」开关（照抄 Airaw `Remove splash screen`：仅 SpringBoard 进程且总开关与该开关同时开启时生效，通过 hook `-[SBSRemoteAlertDefinition initWithXPCDictionary:]` 拦掉启动画面）

## 当前版本：1.0.12

相对 1.0.11 新增「去除 CarPlay 启动界面」开关，default=true，位于设置主页顶部组「启用 CarPlayDate」下方。

说明：原版通过 `CARSplashScreenViewController` 与 `com.apple.CarPlaySplashScreen` 两个字符串识别启动画面，若真机字典描述有出入可能拦不住，这是照抄原版的固有限制。

## 环境与依赖

- iOS 15.0 及以上
- Theos（roothide 方案）
- `mobilesubstrate`、`firmware (>= 15.0)`
- 架构：arm64 + arm64e 双架构，deb `Architecture: iphoneos-arm64e`

## 源码结构

源码包 `CarPlayDate_1.0.12_source.zip` 原样展开在 `CarPlayDate/` 下：

| 路径 | 说明 |
|---|---|
| `CarPlayDate/Tweak.xm` | tweak 主体实现 |
| `CarPlayDate/Makefile`、`control` | Theos 构建配置与 Debian 包元信息 |
| `CarPlayDate/prefs/` | 设置页源码与资源 |
| `CarPlayDate/layout/` | 打包布局与配置 |
| `CarPlayDate/_stage/` | 打包阶段产物（含编译后的 prefs bundle 与 tweak dylib） |

## 构建

在配置好 Theos 与 roothide 工具链的环境下进入 `CarPlayDate/` 执行：

```bash
make FINALPACKAGE=1
```
