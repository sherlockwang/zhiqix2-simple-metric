# 智骑 X2 骑行小窗

实时显示智骑 X2 的功率（W）、速度（km/h）、踏频（rpm）和阻力/坡度，可以给骑行台发送目标坡度，并记录每次骑行的时间、距离、爬升、平均速度、功率和踏频。

- **Windows / macOS**：置顶小窗，拖动功率数字可以把它放到屏幕角落，适合边看视频边骑。
- **Android**：全屏显示（隐藏状态栏和导航栏，从屏幕边缘滑动可临时呼出），横屏时分左右两栏，骑行时屏幕保持常亮。

用 Flutter 写成，蓝牙使用 [universal_ble](https://pub.dev/packages/universal_ble)。旧的 Windows WPF 版本在 `legacy/windows-wpf/`。

## 下载

在 GitHub Releases 下载对应平台的包：

| 平台 | 文件 | 说明 |
|---|---|---|
| Windows 10/11 x64 | `TrainerPower-<版本>-windows.zip` | 解压后运行 `TrainerPower.exe`，需要电脑支持低功耗蓝牙 |
| macOS 12+ | `TrainerPower-<版本>-macos.zip` | 解压得到 `TrainerPower.app`，见下方首次打开说明 |
| Android 7+ | `TrainerPower-<版本>-android.apk` | 直接安装，首次扫描时允许「附近的设备」权限 |

macOS 包没有经过苹果公证，第一次打开会被拦下。可以在「系统设置 → 隐私与安全性」里点「仍要打开」，或者在终端执行：

```sh
xattr -dr com.apple.quarantine /Applications/TrainerPower.app
```

## 使用

踩几圈唤醒骑行台，首次打开时选择自己的 X2，点「连接设备」，下次启动会自动重连。找不到设备时，先断开 Zwift 与骑行台的连接，再点「重新扫描」。

## 骑行记录

点「开始骑行」开始计时，可以暂停和继续。点「结束」后按钮变成「确认结束」，3 秒内再点一次才会结束并保存这次记录。不到 1 秒的骑行不保存。点「记录」可以查看历次骑行，每条右侧的 × 连点两次删除。

- 距离按骑行台上报的速度累计。骑行台超过 5 秒没有数据时，这段时间不计距离。
- 爬升按"距离 × 坡度"累计，只算上坡。坡度优先用骑行台上报的值，没有的话用最后一次发送成功的目标坡度。
- 骑行中每 5 秒存档一次。程序意外退出后再打开，上次的骑行会恢复为暂停状态。

踏频会从三个来源读取：FE-C 第 25 页、FTMS 的瞬时踏频、CPS 的曲柄转数，哪个有数据就显示哪个。三处都没有上报时，踏频显示 `—`。

## 阻力和坡度

第三格优先显示骑行台上报的坡度或阻力等级。两项都缺失时，按功率除以速度（m/s）估算等效阻力（N）。速度低于 1 km/h 或数据不同步时显示 `—`。

点「调坡度」，输入 `2` 并点「应用」即可发送 2% 的目标坡度，`0` 表示平路，负数表示下坡。也可以用 −/+ 按钮每次调 0.5%，调完同样要点「应用」。X2 实机已回报支持模拟坡度。静止时已成功发送 0% 命令，设备未回报执行结果，非零坡度的实际阻力变化仍待骑行验证。

## 开发

需要 Flutter 3.50。

```sh
flutter pub get
flutter test
flutter run -d macos      # 或 windows / 连接的 Android 设备
```

各平台只能在对应系统上编译：macOS 版要在 Mac 上编译，Windows 版要在 Windows 上编译，Android 版需要装 Android SDK。

## 构建与发布

`.github/workflows/build.yml`：

- 推送到 `main` 或提 PR 时：先跑 `flutter analyze` 和测试，再编译三个平台，产物可以在 Actions 页面的 Artifacts 里下载，下载到的就是 zip / apk / aab 本身，不会再套一层压缩包。
- 推送 `v*` 标签时（如 `git tag v0.2.0 && git push origin v0.2.0`）：额外创建 GitHub Release 并上传三个平台的包，版本号取自标签。Google Play 用的 aab 只留在 Artifacts 里，不进 Release。

### Android 签名

| 产物 | 用途 | 命令 |
|---|---|---|
| `.apk` | 直接安装 | `flutter build apk --release` |
| `.aab` | 上传 Google Play | `flutter build appbundle --release` |

不配置签名时，CI 用临时调试密钥签 APK，也不会生成 aab（Google Play 不收调试签名的包）。每次构建的签名都不一样，所以新版装不上，得先卸载旧版。先生成一次正式密钥：

```sh
keytool -genkeypair -v -keystore release.jks -keyalg RSA -keysize 2048 -validity 10000 -alias trainer
base64 -i release.jks | pbcopy
```

在仓库 Settings → Secrets and variables → Actions 添加：

| Secret | 内容 |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | 上面复制的 base64 |
| `ANDROID_KEYSTORE_PASSWORD` | keystore 密码 |
| `ANDROID_KEY_ALIAS` | `trainer` |
| `ANDROID_KEY_PASSWORD` | key 密码 |

`release.jks` 要自己保管好，不要提交进仓库。配好后重新跑一次 CI，Artifacts 里就会多出 `TrainerPower-<版本>-android.aab`。versionCode 取自 CI 运行序号，每次新的运行都会递增。

## 图标

图标由 `tool/icon.swift` 画出，改完在 Mac 上执行 `swift tool/icon.swift` 重新生成各平台文件。
