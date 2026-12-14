# ApexDrama 移动端整包更新

SHIXIAOYANG · 2026/12/14

Android、私人 iOS 和远程核心分别发布。移动端只读各自的整包清单，桌面端沿用 GitHub。Android 的稳定版和预发布通道选择只影响核心。启动和回到前台自动检查至少间隔四小时，手动检查会立即请求。整包未弹窗时才自动检查核心。

## 第一次使用

先安装一次包含新更新入口的构建。旧版即使重新签名，也不会增加新功能。升级前通过 WebDAV 备份收藏和观看记录，保留原应用。安装失败时，不要以卸载旧应用作为重试步骤。

- Android 使用正式签名，并沿用当前安装的 arm64 或 armv7 分包。应用会通过系统设置申请安装权限，返回后重新核验包名、版本、签名和摘要，再打开系统安装器。由用户完成系统确认。测试签名和正式签名不能混用。
- iOS 先按原有流程使用爱思助手签名并覆盖安装，或在授权设备上使用发布完成后显示的 Safari 安装页。后续点击应用中的「立即更新」会交给系统处理。开发证书、签名 App ID 后缀与 Bundle ID 不一致等情况仍可能导致系统拒绝 OTA。电脑安装成功不能证明 OTA 一定可用。

## iOS 日常发布

1. 从正式 Release 获取未签名 IPA。确认 `updates.json` 顶层已有该版本非空 `notes`，构建号与仓库版本规则一致。
2. 在爱思助手使用原签名身份和同一份描述文件签名。工具读取包内信息，文件名保留 `unsigned` 不影响判断。
3. 双击 `tool/publish_ios.bat` 或它的快捷方式，选择已签名的 IPA。核对完整路径后点「是」开始校验并发布。取消选文件或点「否」均不会上传。也可以把 IPA 拖到脚本或快捷方式上，**拖入即校验并发布，不再弹窗确认**。

看到「已发布并回读确认」后，交互终端会显示私人安装页。不要公开截图、完整地址、描述文件、设备列表或签名包。

只想验证文件时，在仓库根目录执行以下命令。`-DryRun` 不会连接服务器。

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tool\publish_ios.ps1 -Ipa 'C:\path\signed.ipa' -DryRun
```

本地需要 Python 3.11+、OpenSSL 3、OpenSSH 和 PowerShell。脚本检查主程序分页、关键签名槽、CMS 签名内容、描述文件授权及有效期。不会上传 `.p12` 或签名私钥。完整信任链、吊销和设备授权最终由系统判断。

本机配置放在 `%LOCALAPPDATA%\ApexDrama\publish\`。`ios.json` 示例为 `{"host":"apex-ota","root":"/srv/apex-app"}`。同目录的 `ssh_config` 用 `Host apex-ota` 指向部署账号、SSH 端口和现有密钥路径。主机公钥需预先核实并记录在用户的 `known_hosts`。也可以成对设置 `APEX_SSH_HOST` 和 `APEX_APP_ROOT` 覆盖本机配置，另可指定 `APEX_SSH_CONFIG` 和 `APEX_SSH_PORT`。发布器和客户端的 `APP_UPDATE_URL` 需一致，使用以 `/` 结尾的 HTTPS 目录。

### 证书续期与隐私

私人通道按已嵌入描述文件的 SHA-256 分目录。重签或新增设备导致描述文件字节变化时，旧安装仍检查原目录。先核对团队、签名 App ID、Bundle ID 和授权设备，再通过电脑或新安装页进行一次覆盖安装。旧通道不会自动迁移，新目录无法和旧目录自动比对身份。

持有完整私人链接的人可以下载包含授权设备信息的 IPA。路径摘要用于隔离通道，不提供逐设备下载认证。只在可信范围分享。入口禁用列表、私人响应缓存和 Referer，过期链接返回 410。如链接泄露，立即从服务目录移走对应私人通道并换用新的描述文件。避免在上游代理和访问日志中记录私人路径。

## Android 正式版同步

正式仓库为 `Sxuan-Coder/open-apex-drama`。在默认分支合入工作流、发布器和该版本的 `updates.json` 条目后再发版。直接发正式 tag 由 `release.yml` 调用 `sync-android.yml`。通过 `tool/promote_release.ps1` 转正时由 `release.released` 事件触发。转正前确认 GitHub CLI 选中正式仓库，避免误操作 fork。也可在主仓 Actions 的 **Sync Android OTA** 手动填入已有正式 tag 重新同步。

主仓 Actions 配置如下。

- Variables `APEX_SSH_HOST`、`APEX_SSH_PORT`、`APEX_APP_ROOT` 对应部署用户和主机、端口、宿主机上以 `/apex-app` 结尾的绝对路径。未配置 `APEX_SSH_HOST` 时跳过同步。`APP_UPDATE_URL` 可选。
- Variable `APEX_ANDROID_CERT_SHA256` 填写从可信正式 APK 经 `apksigner verify --print-certs` 核对的 64 位十六进制证书指纹，不带冒号。
- Secrets `APEX_DEPLOY_KEY` 和 `APEX_KNOWN_HOSTS` 分别提供 Android 专用 SSH 部署密钥与固定主机记录。非默认端口使用 `[主机]:端口` 记录。部署用户需能执行 `python3`、SCP，并且只对 `apex-app/android` 有发布写权限。不要给 Actions 使用服务器管理密钥或私人 iOS 目录权限。

同步任务从正式 Release 下载两份原包，检查签名、包名、版本和 ABI 后才上传。测试包、预发布和未签名 IPA 不会进入正式更新通道。同步失败时先核对服务器的 `latest.json`，不要移动 tag 或覆盖原包。

## HTTPS 入口与故障处理

将 `tool/apex_app.mjs` 与共用入口放在同一目录，导入 `serveApexApp`。在转发请求之前分流 `/apex-app/`，禁止将此前缀的 WebSocket 升级请求转发到其他站点。容器内静态根目录默认为 `/runtime/apex-app`，应只读挂载。宿主机发布路径通过 `APEX_APP_ROOT` 设置。确保服务进程能读取版本文件，私人目录只允许发布账号和服务组进入。现有 `/apex-core/` 保持原样。替换共用入口前做好备份，通过 `node --check` 后在空闲时重启，校验核心清单摘要和整包通道响应。

- `android/latest.json` 和 `ios/<描述文件摘要>/latest.json` 独立切换。首次发布前返回 204。发布后清单禁止缓存，版本文件支持 GET、HEAD 和单区间 Range。
- `publish_mobile.py` 先将文件上传到 `.upload-*`，`activate_mobile.py` 加锁核验并移入 `releases/<版本>/`。HTTPS 回读全部文件并比对长度和 SHA-256 后，原子替换 `latest.json`，再从客户端地址回读一次。
- 切换前失败时旧清单仍生效。可用完全相同的内容重试。中断遗留的 `.upload-*` 不对外开放，确认没有发布任务后可清理。已激活的相同版本、降级和同版本不同内容会被拒绝。切换后回读失败时先核实线上版本，避免误判为没有发布。
- 定位问题先看 `publish_mobile.publish` 的 `stage`、`version` 和文件摘要，再看 `activate_mobile.change` 的 `action`。客户端检查 `UpdateService._checkMobile` 的 `asset` 与 `MobileRelease.parse` 的 `version`。不要把私人 URL 放入日志。

## 无设备回归

```powershell
python -X utf8 tool/test_publish_mobile.py -v
node --test tool/test_apex_app.mjs
flutter test test/mobile_release_test.dart test/update_service_test.dart test/update_downloader_test.dart
```

测试使用临时目录和本机 HTTP 服务。真机覆盖安装、数据保留、iOS 信任链与签名兼容性需另行验证。
