# HyperAnker iOS（非官方重写）

安克 Prime 160W（A2687）蓝牙伴侣的 iOS SwiftUI 重写，协议来自对
HyperAnker-0.2.1-release.apk 的静态拆包分析（未运行 APK 代码）。

**本机没有 Xcode，未能编译/签名，也未经真机蓝牙验证。** 代码是源码工程，
需要你自己打包。

## 打包 IPA

### 方法一：有 Mac + Xcode
1. 打开 `HyperAnkeriOS.xcodeproj`
2. Signing & Capabilities 里选你的 Apple ID 团队，Bundle ID 改成自己的
3. 手机连电脑，选你的 iPhone，Run 即可直接装到手机
4. 要 IPA：Product → Archive → Distribute App → Development/Ad Hoc 导出

### 方法二：没 Mac，用云编译 + 全能签
1. 把整个 `hyperanker-ios` 文件夹传到 GitHub 仓库
2. 用 GitHub Actions 的 macOS runner 编译未签名 IPA（`xcodebuild archive CODE_SIGNING_ALLOWED=NO`，再把 .app 打包成 Payload/*.ipa）
3. 下载 IPA，用全能签导入签名安装（蓝牙权限不需要特殊 entitlement，普通证书即可）

## 使用
1. 先完全退出官方 Anker App（充电器同时只能连一台）
2. 打开本 App，扫描 → 点设备连接，自动走加密握手
3. 没填 user_id 是匿名只读，充电器约 60 秒可能断开；填入 Anker 账号的
   user_id（40 位十六进制）后重连才有长连接和写入能力
4. 界面底部可打开协议日志，连接失败时把日志截图发回排查

## 已实现
扫描/连接、现代 ECDH+AES-GCM 握手、0x0200 状态轮询、端口开关（0x0207）、
定时关断（0x0209）、亮度（0x0204）、锁屏（0x0203）、方向（0x020B）、
自动旋转（0x020D）、充电模式（0x0206）、固定分配（0x0205）、
自定义功率包络（0x0206 A3）、屏保选择（0x021F）。

## 未实现/未验证
- 短信验证码登录换 user_id（APK 走 aiot-api-cn.anker.com.cn 的
  /passport/phone_verification_code + login，iOS 版先手动填 user_id）
- 自定义屏保图片上传（0x0220/0x0221 分块传输，未移植）
- 每口协议开关（0x021D，云端下发 TLV，未移植）
- 实时功率字段偏移：APK 混淆后未能完全还原 AC/AD/AE 结构内功率偏移，
  当前只解析线缆/充电代码，功率数值可能显示 0，靠日志回读再修
- Legacy AES-CBC 旧固件握手未移植（APK 有，现代握手失败时安卓版会回退）
- 全部蓝牙流程未经实机验证，握手命令顺序/字段可能需按日志调整
