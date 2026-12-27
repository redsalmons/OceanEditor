# OceanEditor 各平台编译方案

本文说明如何将 **OceanEditor** 编译为各平台的正式安装包（本地构建与 GitHub Actions CI）。

---

## 1. 构建期变量（必须/按需注入）

个人与部署相关配置不会硬编码在源码中，统一通过以下 4 个变量在构建期注入：

| 变量名 | 注入方式 | 默认值（占位符） | 用途 |
|---|---|---|---|
| `OD_LICENSE_SERVER` | Flutter `--dart-define=OD_LICENSE_SERVER=...` | `http://localhost:8080` | 授权服务器基地址（Pro 购买验证 / 绑定邮箱） |
| `OD_GOOGLE_CLIENT_ID` | 同名环境变量 或 CMake `-DOD_GOOGLE_CLIENT_ID=...` | `your-google-client-id.apps.googleusercontent.com` | Gmail OAuth2 客户端 ID |
| `OD_MS_CLIENT_ID` | 同名环境变量 或 CMake `-DOD_MS_CLIENT_ID=...` | `your-microsoft-client-id` | Outlook / Microsoft OAuth2 客户端 ID |
| `OD_GOOGLE_CLIENT_SECRET` | 同名环境变量 或 CMake `-DOD_GOOGLE_CLIENT_SECRET=...` | `your-google-client-secret` | Google Desktop OAuth2 client secret |

> C++ 内核的 `packages/oceandiary_core/src/CMakeLists.txt` 会自动读取 `OD_GOOGLE_CLIENT_ID`、`OD_MS_CLIENT_ID`、`OD_GOOGLE_CLIENT_SECRET` 环境变量并传给编译器；在本地或 CI 中直接 `export` 即可。

### GitHub Actions Secrets

仓库 `.github/workflows/package.yml` 已接入上述 4 个仓库级 Secrets：

- 位置：GitHub 仓库 → **Settings → Secrets and variables → Actions**
- 安全性：Secrets 静态加密、日志自动脱敏、外部 fork PR 不会收到 Secrets。
- 注意：这 4 个值最终会被编进客户端产物，**切勿**将真正的服务端私钥（如 ODL1 签发私钥、`OD_LC_APPLE_SECRET`、`OD_LC_ADMIN_TOKEN`、App Store/Play 签名证书）放进客户端构建变量。

如果是基于本仓库打造独立产品，还需替换：
- `packages/oceandiary_core/src/od_license.cpp` 中的 `kLicensePubB64`（ODL1 离线验签公钥）
- 各平台的 Bundle ID / `applicationId` / 应用名 / 图标

---

## 2. 平台编译矩阵总览

| 平台 | 架构 | 原生依赖策略 | 产物格式 | CI Runner |
|---|---|---|---|---|
| **macOS** | universal (`x86_64` + `arm64`) | `third_party` 静态 OpenSSL + curl xcframeworks | `Adamant.app`（zip） | `macos-latest` + `macos-15-intel` → `macos-universal` |
| **iOS** | `arm64` | `OceanDeps.xcframework`（OpenSSL + curl 合并静态库） | `Runner.app`（未签名 zip） | `macos-latest` |
| **Android** | `arm64-v8a` / `armeabi-v7a` / `x86_64` | `third_party` 静态 OpenSSL + curl + NDK `libz` | split-per-abi `.apk` | `ubuntu-latest` |
| **Windows** | `x64` / `arm64` | vcpkg `{x64,arm64}-windows-static-md`（OpenSSL/zlib/curl）+ 打包 VC runtime DLL | `.zip`（可配合 `app/installer/setup.nsi` 打 NSIS 安装包） | `windows-latest` / `windows-11-arm` |
| **Linux** | `x86_64` / `arm64` | `third_party` 全静态 OpenSSL + zlib + curl；仅动态链接 `libc` 与 `flutter_secure_storage` 拉入的 `dbus`/`glib`（libsecret） | `.deb` + `.rpm` | `ubuntu-latest` / `ubuntu-24.04-arm` |

> 说明：Flutter 不支持 Windows 32 位（x86），因此 Windows 仅提供 `x64` 与 `arm64`。

---

## 3. 各平台本地编译步骤

以下依赖脚本均在仓库**根目录**执行；`flutter` / `fastforge` 命令在 `app/` 目录执行。

先导出 OAuth 环境变量（所有平台通用）：

```sh
export OD_GOOGLE_CLIENT_ID="你的-google-client-id"
export OD_MS_CLIENT_ID="你的-ms-client-id"
export OD_GOOGLE_CLIENT_SECRET="你的-google-client-secret"
```

### 3.1 macOS（universal）与 iOS

环境：macOS + Xcode + Flutter 3.44+。

```sh
# 1. 构建静态原生依赖并打包 xcframework（一次）
./tools/build_openssl.sh all-apple
./tools/build_openssl.sh libssl
./tools/build_openssl.sh xcframeworks
./tools/build_curl.sh all-apple
./tools/build_curl.sh xcframeworks

# 2. 编译 App
cd app
flutter build macos --release --dart-define=OD_LICENSE_SERVER=https://your-domain
# 产物: app/build/macos/Build/Products/Release/Adamant.app（实测主二进制已为 x86_64 + arm64 universal）

# iOS（未签名测试包；正式上架请在 Xcode 配置证书或使用 flutter build ipa）
flutter build ios --release --no-codesign --dart-define=OD_LICENSE_SERVER=https://your-domain
# 产物: app/build/ios/iphoneos/Runner.app
```

> 若 CI 在单架构 runner 上分别产出了 `arm64` 与 `x86_64` `.app`，可使用 `./tools/macos_universal.sh <arm64.app> <x86_64.app> <out.app>` 进行 `lipo` 合并。

### 3.2 Android

环境：JDK 17 + Android SDK/NDK（设置 `ANDROID_NDK_ROOT`）。

```sh
# 1. 构建三个 ABI 的静态依赖
export ANDROID_NDK_ROOT=/path/to/ndk
./tools/build_openssl.sh all-android
./tools/build_openssl.sh libssl-android
./tools/build_curl.sh all-android

# 2. 编译分 ABI APK（或改用 flutter build appbundle）
cd app
flutter build apk --release --split-per-abi --dart-define=OD_LICENSE_SERVER=https://your-domain
# 产物: app/build/app/outputs/flutter-apk/app-*-release.apk
```

### 3.3 Windows（x64 / arm64）

环境：Visual Studio 2022（C++ 桌面开发工作负载）+ Flutter + vcpkg。

```powershell
# 1. 安装静态依赖（会自动检测主机架构选择 {x64,arm64}-windows-static-md）
./tools/setup_openssl_windows.ps1

# 导出脚本打印的目录（示例为 x64）
$env:OPENSSL_ROOT_DIR = "C:/vcpkg/installed/x64-windows-static-md"
$env:ZLIB_ROOT        = "C:/vcpkg/installed/x64-windows-static-md"
$env:CURL_ROOT        = "C:/vcpkg/installed/x64-windows-static-md"
$env:OD_GOOGLE_CLIENT_ID     = "..."
$env:OD_MS_CLIENT_ID         = "..."
$env:OD_GOOGLE_CLIENT_SECRET = "..."

# 2. 编译 Release
cd app
flutter build windows --release --dart-define=OD_LICENSE_SERVER=https://your-domain

# 3. 拷贝 VC 运行时 DLL 到 Release 目录后打包
$rel = "build/windows/x64/runner/Release"
Copy-Item "$env:VCToolsRedistDir\x64\Microsoft.VC143.CRT\*.dll" $rel -ErrorAction SilentlyContinue
Compress-Archive -Path "$rel/*" -DestinationPath "../adamant-windows-x64.zip"
```

如需生成安装向导，可用 NSIS 运行 `app/installer/build.ps1`（基于 `app/installer/setup.nsi`）。

### 3.4 Linux（x86_64 / arm64，除 libc 与 dbus/glib 外全静态）

环境：对应架构的 Linux + 系统构建工具：

```sh
sudo apt-get update
sudo apt-get install -y clang cmake ninja-build pkg-config build-essential \
  libgtk-3-dev liblzma-dev libsecret-1-dev rpm patchelf dpkg-dev
```

```sh
# 1. 构建静态 OpenSSL（强制 --libdir=lib）+ zlib + curl（将 <arch> 替换为 x86_64 或 arm64）
ARCH=x86_64   # 或 arm64
./tools/build_openssl.sh "linux-$ARCH"
./tools/build_openssl.sh "libssl-linux-$ARCH"
./tools/build_curl.sh "linux-$ARCH"   # 会自动调用 tools/build_zlib.sh 编译 static libz.a

# 2. 使用 fastforge 打包 .deb 与 .rpm
cd app
flutter pub get
dart pub global activate fastforge
export PATH="$PATH:$HOME/.pub-cache/bin"
fastforge package --platform linux --targets deb,rpm \
  --build-dart-define OD_LICENSE_SERVER=https://your-domain
# 产物: app/dist/*.deb 与 app/dist/*.rpm
```

核心静态链接要点：
- `packages/oceandiary_core/src/CMakeLists.txt` 的 Linux 分支仿照 Android 使用 `third_party/{openssl,zlib,curl}/linux-<arch>` 的 `STATIC IMPORTED` 库，并加上 `-Wl,--exclude-libs,ALL` 隐藏静态库符号。
- 打包元数据位于 `app/linux/packaging/deb/make_config.yaml` 与 `app/linux/packaging/rpm/make_config.yaml`。
- 唯一保留的动态系统依赖为 `glibc` 以及 `flutter_secure_storage`（libsecret）所需之 `dbus`/`glib` 栈。

---

## 4. 使用 GitHub Actions 自动打包

1. `push` 到 `main` 分支：仅运行 `test` 门禁（`flutter analyze` + `flutter test test/`）。
2. 推送 `v*` 标签，或在 Actions 页面手动运行 **Package all platforms**（`workflow_dispatch`）：触发全平台打包，产物上传至该次 Run 的 Artifacts 面板。
3. 本仓库为 **public**，因此 `ubuntu-24.04-arm` 与 `windows-11-arm` 托管 runner 可免费使用。
