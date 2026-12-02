# BatteryBar · 蓝牙电量

Show the battery level of your connected Bluetooth devices in the macOS menu bar.

在 macOS 菜单栏显示已连接蓝牙设备的电量。

```
🎧 50%　🖱 95%
```

## Features / 特点

- Earphones over classic Bluetooth and mice or other BLE devices, both supported.
  耳机走经典蓝牙、鼠标等 BLE 设备，两条通道都覆盖。
- Devices appear when connected, disappear when disconnected.
  连上就出现，断开就消失。
- Launch at login, toggled from the menu.
  菜单里可勾选开机启动。
- No network, no telemetry. Everything stays on your Mac.
  不联网、不上报，数据不出本机。

## Requirements / 环境

macOS 13 or later. Command line tools only, no Xcode project needed.

macOS 13 以上，只要命令行工具，不需要 Xcode 工程。

## Build / 构建

```bash
git clone https://github.com/shiyuenianwu/BatteryBar.git
cd BatteryBar

swiftc -O -o BatteryBar main.swift \
  -framework Cocoa -framework IOBluetooth \
  -framework CoreBluetooth -framework ServiceManagement

mkdir -p BatteryBar.app/Contents/MacOS BatteryBar.app/Contents/Resources
cp BatteryBar BatteryBar.app/Contents/MacOS/
cp Info.plist BatteryBar.app/Contents/
cp AppIcon.icns BatteryBar.app/Contents/Resources/
codesign --force --sign - BatteryBar.app
```

## Install / 安装

App 的显示名是「蓝牙电量」，bundle identifier 为 `local.lisan.dianliang`。

```bash
pkill -f "/Applications/蓝牙电量.app"

ditto BatteryBar.app "/Applications/蓝牙电量.app"

/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "/Applications/蓝牙电量.app"

open "/Applications/蓝牙电量.app"
```

First launch asks for Bluetooth permission. Grant it in System Settings → Privacy & Security → Bluetooth.

首次运行会请求蓝牙权限，去「系统设置 → 隐私与安全性 → 蓝牙」里打开。

Rebuilding changes the ad-hoc signature, which can invalidate the Bluetooth permission. Grant it once more after each build.

改代码重编译后 ad-hoc 签名会变，蓝牙授权可能失效，需要重新勾一次。

## How it works / 实现说明

Two different channels, because macOS exposes them in different ways.

两条通道分开处理，因为 macOS 对它们的方式不一样。

- **Classic Bluetooth** (headsets): reads `batteryPercentSingle` from `IOBluetoothDevice`. That value is cached per process session, so the app spawns a short-lived child process (`--dump`) every 20 seconds to get a fresh read.
  经典蓝牙：读 `IOBluetoothDevice` 的 `batteryPercentSingle`，这个值是会话级缓存，所以每 20 秒用 `posix_spawn` 起一个子进程重新读。
- **BLE** (mice, keyboards): reads characteristic `0x2A19` of service `0x180F` through CoreBluetooth. Polled every 5 seconds, since there is no system notification for "a device just connected". Disconnects do have a callback, so those are instant.
  BLE：通过 CoreBluetooth 读 0x180F 服务的 0x2A19 特征，5 秒轮询一次。断开有回调所以是秒级，连上只能靠轮询。

## Limitation / 已知限制

- Uses a private IOBluetooth API, so it **cannot be submitted to the App Store**. Build it yourself and use it locally.
- Only devices that actually report a battery level will show up. Some headsets and gamepads never report one.

用的是 IOBluetooth 私有接口，**不能上架 App Store**，自己编译本地用。只显示真的会报电量的设备，有些耳机和手柄读不到。

## Distribution plan / 分发计划

No Apple Developer Program membership for now, so there is no notarized build to download. Build it yourself, or buy the account later if it ever needs to be handed to non-developers.

暂时不买 Apple 开发者账号（¥688/年），所以不提供公证过的安装包。想用的自己编译；哪天真要给不懂技术的人用，再考虑买账号签 Developer ID。

## Icon / 图标

`makeicon6.swift` draws the icon with AppKit. To regenerate:

```bash
swift makeicon6.swift
mkdir AppIcon.iconset
for s in 16 32 128 256 512; do
  sips -z $s $s icon-v6.png --out AppIcon.iconset/icon_${s}x${s}.png
  sips -z $((s*2)) $((s*2)) icon-v6.png --out AppIcon.iconset/icon_${s}x${s}@2x.png
done
iconutil -c icns AppIcon.iconset -o AppIcon.icns
```

## Menu / 菜单

- Device list with name, level and which channel it came from
- Refresh now
- Launch at login (`SMAppService.mainApp`, stays in sync with System Settings)
- Quit

## License

MIT
