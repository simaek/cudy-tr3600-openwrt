# Cudy TR3600 v1 OpenWrt

为 Cudy TR3600 v1（R126）从源码构建 OpenWrt。初始配置包含 LuCI Web 界面。

## 特性

- 固件沿用 OpenWrt 25.12.7 官方 `mediatek/filogic` 的配置基线（`config.buildinfo`），补齐 TR3600 v1 设备支持，并应用社区的风扇、LED 和无线 MAC 修复。
- 默认 LAN `192.168.1.1`，无密码，无线默认关闭。
- 独立构建 Maofan 主题和仪表盘的 APK，可按需安装。

## 构建

### 固件编译

在 GitHub 的 **Actions → Build Cudy TR3600 v1 → Run workflow** 运行。向 `main` 推送构建配置、脚本或工作流的改动也会启动
构建。默认按 runner 的 CPU 数并行，可通过手动输入 `jobs` 覆盖。

[`configs/sources.env`](configs/sources.env) 固定 OpenWrt 标签和源码提交，feeds 使用该标签自带的固定提交。
Cudy 官方 R126 设备树和 UBI 补丁随仓库保存，本地补丁将 R126 接到 OpenWrt 的驱动，并补齐 PR #24596 对应的设备、镜像、网口
和 failsafe 支持。随后应用由 hyqhyq3 社区补丁适配的风扇、状态灯和无线 MAC 修复。来源和具体适配见 [补丁说明](patches/README.md)。
构建配置由 [`scripts/prepare.sh`](scripts/prepare.sh) 从已下载的官方 `config.buildinfo` 生成。

构建依次准备源码、下载依赖、构建主机工具与交叉工具链、编译固件并验证产物。普通构建可以跨运行复用下载和 ccache。工具链检
查点按工作路径、runner 镜像、系统编译器、源码和生效配置精确匹配，工具链成功后即保存。打开 SSH 的运行可以验证临时调整，
缓存写入限于普通构建。

### 软件包编译

在 GitHub 的 **Actions → Build OpenWrt APKs → Run workflow** 手动运行。向 `main` 推送 APK 工作流、`configs/sources.env` 或 `packages/` 下的改动也会触发构建。

APK 的构建目标为 OpenWrt 25.12.7 的 `mediatek/filogic`（ARM64）。工作流按 [版本配置](configs/sources.env) 下载并校验对应的官方 SDK。`packages/build-apks.sh` 根据 [软件源配置](packages/feeds.conf) 构建 Maofan APK，并应用 `packages/patches/` 中的对应补丁。

签名需要在仓库的 **Settings → Secrets and variables → Actions** 中设置 `APK_SIGNING_PRIVATE_KEY`。该私钥必须与[仓库中的 APK 公钥](packages/keys/cudy-tr3600-apk.pem)配对。工作流签名并验证 APK，然后生成并验证软件源索引 `packages.adb`。

登录 GitHub，打开 **Build OpenWrt APKs** 的一次成功运行，从 **Artifacts** 下载 `openwrt-<版本>-mediatek-filogic-apks-<运行号>-<尝试次数>`。产物保留 30 天，包含已签名的 APK、公钥 `cudy-tr3600-apk.pem`、软件源索引和 `sha256sums`。解压后运行 `sha256sum -c sha256sums` 核对文件完整性，macOS 可用 `shasum -a 256 -c sha256sums`。 [APK 构建记录](https://github.com/simaek/cudy-tr3600-openwrt/actions/workflows/build-apks.yml)

#### 发布软件源

1. 在 Cloudflare 创建 [Direct Upload Pages 项目](https://developers.cloudflare.com/pages/get-started/direct-upload/)，生产分支设为 `main`。为该账户创建具有 **Cloudflare Pages: Edit** 权限的 API Token。
2. 在 GitHub 仓库的 **Settings → Secrets and variables → Actions**，把账户 ID 和 Pages 项目名分别设为变量 `CLOUDFLARE_ACCOUNT_ID` 和 `CLOUDFLARE_PAGES_PROJECT_NAME`，把 Token 设为 Secret `CLOUDFLARE_API_TOKEN`。
3. 在 `main` 运行 **Build OpenWrt APKs**。签名产物上传后，发布任务会检查 SHA-256 和 Pages 的 25 MiB 单文件限制，再部署并回读索引与公钥。项目名未配置时，工作流仍生成可下载的 Artifact。

Pages 部署成功后，可在运行摘要中找到实际的索引地址。OpenWrt 25.12.7 的地址格式为 `https://<Pages 域名>/openwrt-25.12.7/mediatek-filogic/packages.adb`，同一目录下有 APK、公钥 `cudy-tr3600-apk.pem` 和校验清单。导入公钥后，可以把索引 URL 加入路由器的 `/etc/apk/repositories.d/customfeeds.list`，再运行 `apk update`。每次部署发布本次构建的 OpenWrt 版本目录。

### SSH 调试

先给 GitHub 账号添加 SSH 公钥。手动运行时将 `ssh_debug` 设为 `before-build`、`on-failure` 或 `both`，然后在相应步骤的
日志中复制 SSH 命令。登录仅接受触发者的 GitHub SSH 公钥，重新运行时也允许重跑者登录。等待首次连接的时限为 15 分钟。

编译前断点会等源码、feeds 和初始配置准备好。可以在终端修改选包，也可以试运行任意构建命令。

```bash
cd "$GITHUB_WORKSPACE/openwrt"
make menuconfig
make -j1 V=s                 # 需要查看详细编译输出时运行
```

输入 `exit` 返回工作流。编译前改过的配置会重新生成并用于后续构建，同一 runner 上的编译进度可继续使用。失败后断点适合复现报错和检查文件；退出后原失败状态会保留。SSH 调整过的配置可从诊断产物的 `selected.config` 取回。

### 构建产物

- **Firmware** 包含已校验的设备镜像、软件包清单、`profiles.json` 和 `sha256sums`。下载、校验及安装步骤见[刷机](#刷机)。
- **Build** 包含生效配置、源码与 feeds 提交、应用的补丁、各阶段日志和 ccache 统计。编译失败时也会尝试上传该产物。

## 刷机

### 准备镜像

核对机身标签为 **Cudy TR3600 1.0（v1／R126）**。将电脑用网线接到路由器 LAN 口，备份原有配置，并在整个刷机和重启过程中保持供电。首次安装分两步，从原厂后台刷入 Cudy 中间固件，再从中间系统刷入本项目的完整 OpenWrt。

- **Cudy 中间固件。** 打开 [Cudy TR3600 1.0 官方下载页](https://www.cudy.com/zh-cn/pages/download-center/tr3600-1-0)，找到中间固件开发包 [`Develop_files_for_TR3600.zip`](https://www.cudy.com/cdn/shop/files/Develop_files_for_TR3600.zip?v=4621844316444592836)。解压并阅读包内 `readme.txt`，取出 `Intermediate firmware/cudy_tr3600-v1-sysupgrade_260715.bin`。
- **本项目完整 OpenWrt。** 登录 GitHub，打开 **Build Cudy TR3600 v1** 的一次成功运行，从 **Artifacts** 下载 `tr3600-v1-firmware-<运行号>-<尝试次数>`。固件产物保留 30 天，过期后可查看其他仍有产物的成功运行。在解压目录执行 `sha256sum -c sha256sums`，macOS 可用 `shasum -a 256 -c sha256sums`。刷入闪存的文件以 `-cudy_tr3600-v1-squashfs-sysupgrade.bin` 结尾。`initramfs-kernel.bin` 用于内存启动。 [固件构建记录](https://github.com/simaek/cudy-tr3600-openwrt/actions/workflows/build.yml)

### 首次从 Cudy 原厂固件安装

1. **在原厂后台刷入中间固件。** 打开当前 Cudy 管理地址，默认是 `http://cudy.net` 或 `http://192.168.10.1`。在管理后台的 **固件** 页面选择本地升级，上传 `cudy_tr3600-v1-sysupgrade_260715.bin`，等待路由器自动重启。原厂后台这一步只上传 Cudy 中间固件。 [Cudy 原厂固件升级说明](https://www.cudy.com/blogs/faq/how-to-upgrade-the-firmware-of-cudy-router)
2. **重新连接中间系统。** 如果电脑还留着原厂网段的地址，重新插拔网线或更新 DHCP 租约。打开 `http://192.168.1.1` 登录 LuCI。如果默认地址未响应，先核对电脑通过 LAN 获取的网关。在概览中确认系统为 `OpenWrt 25.12-SNAPSHOT-CUDY`，再继续。
3. **刷入完整 OpenWrt。** 在中间系统的 LuCI 打开 **系统 → 备份 / 升级**，选择 **刷写新的固件镜像**，上传刚校验过的本项目 `squashfs-sysupgrade.bin`。取消勾选 **保留配置**，确认镜像通过检查后开始刷写。若镜像校验或设备匹配检查失败，先核对文件和设备型号。
4. **确认启动。** 等待路由器自动重启，通过 LAN 重新访问 `192.168.1.1`，在 LuCI 概览中核对型号和 OpenWrt 版本，并设置管理员密码。也可以通过 SSH 运行 `ubus call system board`、`cat /etc/openwrt_release` 和 `cat /proc/cmdline`，核对设备、版本和实际启动槽。

### 通过 SSH 刷入完整 OpenWrt

确认路由器已经运行 Cudy 中间系统或本项目的兼容固件。若已运行本项目固件，先按下节核对启动槽。把已校验的完整镜像上传到路由器的 `/tmp/tr3600-sysupgrade.bin`，登录 SSH 后执行：

```sh
sysupgrade -T /tmp/tr3600-sysupgrade.bin && sysupgrade -n /tmp/tr3600-sysupgrade.bin
```

`-T` 先检查镜像，`-n` 清除旧配置。从原厂经中间系统首次迁移时使用这组命令。开始写入后等待自动重启。

### 已安装本项目固件后的升级

先通过 SSH 查看 `cat /proc/cmdline`，确认 `boot_param.boot_image_slot=0`、`ubi.rootfs_volume=rootfs`，即当前从槽 0（`kernel`／`rootfs`）启动。备份配置后，在 LuCI 上传对应版本的完整 `squashfs-sysupgrade.bin`，或使用上面的 SSH 流程。本项目兼容版本间升级时，可在 LuCI 勾选 **保留配置**，或在镜像检查通过后省略 `sysupgrade` 的 `-n` 参数。

实际写入由当前运行的系统执行。本项目使用通用 NAND 升级逻辑，目标为槽 0。若当前在槽 1 或来自其他改过 UBI 布局的固件，先核对启动槽和 UBI 卷，再决定迁移方法。备用槽的备份、删除、恢复及可写卷扩容见 [TR3600 备用槽与存储说明](docs/tr3600-single-slot-storage.md)。

### 启动异常与恢复

先通过有线 LAN 重新获取地址，确认设备是否已重启和管理地址是否发生变化。如果无法进入系统，可使用已在该设备上验证的内存启动方案。计划恢复原厂时，从上面的 TR3600 1.0 下载页选择原厂固件，并核对设备适用的恢复流程。 [Cudy 官方恢复指引](https://www.cudy.com/blogs/faq/how-to-recovery-the-cudy-router-from-openwrt-firmware-to-cudy-official-firmware)

## 使用心得

### 中文包

```bash
apk update
apk add luci-i18n-base-zh-cn \
  luci-i18n-firewall-zh-cn \
  luci-i18n-package-manager-zh-cn \
  luci-i18n-attendedsysupgrade-zh-cn
```

### Maofan 主题与仪表盘

按[软件包编译](#软件包编译)一节下载并校验产物。在路由器上准备空目录 `/tmp/tr3600-apks/`，将同一次构建中的 `cudy-tr3600-apk.pem` 和要安装的 APK 上传到该目录，保留文件名中的版本号。通过 SSH 导入公钥。 [仓库公钥](packages/keys/cudy-tr3600-apk.pem)

```sh
mkdir -p /etc/apk/keys &&
  cp /tmp/tr3600-apks/cudy-tr3600-apk.pem /etc/apk/keys/cudy-tr3600-apk.pem &&
  chmod 0644 /etc/apk/keys/cudy-tr3600-apk.pem
```

安装并启用主题后，刷新 LuCI。

```sh
apk add /tmp/tr3600-apks/luci-theme-maofan-*.apk &&
  uci set luci.main.mediaurlbase='/luci-static/maofan' &&
  uci commit luci
```

安装仪表盘时，在同一条命令中安装应用和数据包。

```sh
apk add /tmp/tr3600-apks/luci-app-maofan-*.apk /tmp/tr3600-apks/maofan-data-*.apk
```

### 无线

OpenWrt 默认不会开启无线射频，因此需要使用网线连接 LAN 口，开启无线配置。没有配置国家代码时，5G 高频段（149+）无法使用，
建议根据所在地区先配置国家代码。 160 MHz 能否启动依赖当地法规、可用信道、DFS检测和客户端支持，
DFS 检测会在启动无线时检查雷达干扰，会导致无线 SSID 广播延迟， 如果检测到雷达信号干扰会自动回退到 80 MHz。实际协商频率以设备显示为准。

建议的配置如下：

国家代码：CN
SSID：OpenWrt（同名表示双频合一）
模式：BE
频段：2.4 GHz / 5 GHz
信道：6（2427 MHz）/ 64（5329 MHz）
频宽：160 MHz
加密：WPA2-PSK/WPA3-SAE Mixed Mode
密码：<your_password>

### Nikki

通过 SSH 登录路由器。首次安装时运行 [Nikki 官方软件源脚本](https://github.com/nikkinikki-org/OpenWrt-nikki/blob/main/feed.sh)。脚本根据系统版本和架构选择软件源，导入 APK 公钥并刷新索引。

```sh
wget -O - https://github.com/nikkinikki-org/OpenWrt-nikki/raw/refs/heads/main/feed.sh | ash
```

确认索引刷新没有报错后，安装 Nikki、LuCI 页面和简体中文包。

```sh
apk add nikki luci-app-nikki luci-i18n-nikki-zh-cn
```

安装完成后刷新 LuCI，在 **服务 → Nikki** 打开配置页面。

## 鸣谢

- [openwrt/openwrt](https://github.com/openwrt/openwrt/tree/v25.12.7) 提供 OpenWrt 25.12.7 源码、官方构建配置和 Filogic SDK。
- [Cudy](https://www.cudy.com/zh-cn/pages/download-center/tr3600-1-0) 提供 R126 设备树、UBI 补丁和中间固件。
- soapmancn 提交了 TR3600 v1 设备支持（[PR #24581](https://github.com/openwrt/openwrt/pull/24581)）及其 25.12 回移（[PR #24596](https://github.com/openwrt/openwrt/pull/24596)）。
- [hyqhyq3/openwrt-cudy-tr3600](https://github.com/hyqhyq3/openwrt-cudy-tr3600/blob/a9aa917c3a3fe3a2fb88572b77aea4f48a635549/cudy-tr3600-v1-fixes.patch) 提供风扇温控、LED 和无线 MAC 修复。
- [huladabang/luci-theme-maofan](https://github.com/huladabang/luci-theme-maofan/tree/c9e3261bfbc8ed05192b81d4aec982d86a3dfea9) 提供 Maofan 主题、仪表盘和数据包。
- [nikkinikki-org/OpenWrt-nikki](https://github.com/nikkinikki-org/OpenWrt-nikki) 提供可选安装的 Nikki 插件和软件源。

## 许可证

本仓库原创部分采用 [MIT 许可证](LICENSE)，版权归 Chris Hsueh。引入的源码、设备树、第三方补丁和软件包，以及固件与 APK 中的第三方组件，遵循各自的上游许可和版权声明。
