# S3 Recorder Exporter · 小米手表 S3 录音导出

一个为 Xiaomi Watch S3 设计的中文本地录音备份工具。使用 EasyFace 表盘中的 Lua 程序读取**自己拥有且有权读取的**录音，通过本地副本及 AstroBox 的设备日志拉取功能，将原始 Ogg Opus 录音保存到电脑。

> [!IMPORTANT]
> V7 CN 已完成开发环境模拟测试、EasyFace 编译、固定 ID 包头修改，以及项目作者的 Watch S3 真机测试。V5 曾在国行 Watch S3 eSIM（固件 4.7.0）上完成实际录音导出与播放验证。其他型号、地区及固件的兼容性仍需验证。首次使用建议先备份一条非敏感测试录音。

## 界面预览

以下为 **V7 的界面模拟渲染（合成测试数据，并非真机照片）**。图片已按手表圆形屏幕裁切，圆外透明；实际字体、排版与颜色可能因设备固件略有差别。

| 扫描入口 | 录音首页 | 录音详情 |
| :---: | :---: | :---: |
| <img src="docs/images/start.png" width="220" alt="开始扫描"> | <img src="docs/images/home.png" width="220" alt="扫描完成"> | <img src="docs/images/record.png" width="220" alt="录音详情"> |
| 批量操作 | 批量进度 | 完成结果 |
| <img src="docs/images/menu.png" width="220" alt="批量操作菜单"> | <img src="docs/images/batch.png" width="220" alt="批量处理进度"> | <img src="docs/images/done.png" width="220" alt="处理完成"> |

清理前需要二次确认：

<img src="docs/images/confirm.png" width="220" alt="已备份后确认清理临时副本">

## 功能

- 自动读取录音索引；无须手工填写录音名称，支持重新扫描。
- 单条、批量复制；分段执行、暂停、继续及已有副本复核。
- 原始录音仅以只读模式打开；复制过程中逐字节核对数据及计算 Adler32 校验值。
- 电脑端提供离线 HTML 工具，恢复原始录音名称、校验与另存。
- 只清理当前索引中能够验证归属的本工具临时副本，保留自带录音机中的原始音频。
- 全中文圆屏界面；不内置在线服务、账号系统或自动上传功能。

## 下载与安装

**[下载 V7 CN 预编译 .face 安装包](https://github.com/LS3213/s3-recorder-exporter/releases/tag/v7.0.0)**

在 Releases 的 Assets 中下载 `S3_Recorder_V7_FixedID.face`，通过 AstroBox 安装至 Watch S3 并启用。普通用户无需下载编译器。

- 固定表盘 ID：`1478179942`
- 文件大小：153,180 字节
- SHA-256：`c1c1d6ddb35f25d9aa9e1b4559474960130fcb21912802b77f87254c73a1677d`

### 自行编译（可选）

#### 准备

- Xiaomi Watch S3（已验证的先前版本为国行 eSIM；其他版本需要实测）。
- EasyFace Gen2 Compiler V4.51（自行获取，不随本仓库分发）。
- AstroBox（自行安装并完成合法配对）。
- Windows PowerShell 5.1 或 PowerShell 7。

已编译的安装包通过 GitHub Releases 分发；源工程保留供自行编译。

#### 生成固定 ID 表盘

下载本仓库源代码并解压，在 PowerShell 中进入仓库根目录：

```powershell
.\tools\Build-FixedId.ps1 -Compiler "D:\EasyFace_Gen2_CompilerV451\Compiler.exe"
```

成功后查看 `dist/S3_Recorder_V7_FixedID.face`。脚本会保留编译原件，对已知格式的表盘包头进行校验，只把 ID 字段设为固定的 `1478179942`，回读验证后另存。遇到未知包头或编译器输出的不同 ID 会停止，不会盲目修改。若新的编译器原始 ID 不同，先核对新包头后，才可通过 `-ExpectedCompilerId` 指定该值。脚本根据已验证的手工操作整理，尚未在 Windows 中完整执行回归。

也可以直接通过 EasyFace 打开 `RecorderUniversal.fprj`（设备：Mi Watch S3，DeviceType 362），检查和编译工程。该工程的运行画布为 466×466，编译要求预览资源为 464×464；两者不应混淆。EasyFace GUI 默认生成的 ID 不一定是固定发布 ID。

固定 ID 用于同项目后续版本统一标识；并非官方分配，不保证与所有其他表盘绝无冲突。首次安装请确认不会替换已有的重要表盘。安装后若无法显示或运行，请切回其他表盘；不要通过重置手表来排查。

### 本地导出流程

1. 在 AstroBox 完成配对后安装并启用表盘。首次使用建议先创建一条不含隐私的短测试录音。
2. **断开手表与手机互联网连接，保留蓝牙。** 不使用云端反馈、日志上传或聊天软件分享。
3. 手表点击「开始扫描」，进入「浏览录音」进行单条复制，或「批量操作」→「一键复制全部」。
4. 等待「复制完成，校验通过」。若进度不动，按「继续复制」或「继续处理」。此时仍未传到手机。
5. 手机 AstroBox → 设置 → 神秘妙妙工具 → 获取设备日志。仅本地保存归档，使用 USB 传给电脑（先不要恢复联网）。
6. 解压日志归档，打开仓库中的 [电脑端校验与恢复工具](PC/Verify-and-recover.html)，选取解压后包含副本的 `log/offlinelog` 文件夹。
7. 核对全部录音的恢复结果并试听，点击「保存原录音」另存。原始格式为 Ogg Opus，可使用支持 Opus 的播放器播放。如果需要 WAV，建议在电脑上用本地工具转换并保留原始 .opus。
8. 确认备份成功后，再到表盘清理临时副本。重新拉取本地日志检查不再出现工具副本后，再考虑恢复联网。

**注意：** 设备日志归档可能含有录音与其他敏感诊断数据。仅在自己的设备上本地操作，切勿上传整包日志。设备可能保留历史诊断归档；本工具不会删除系统生成的历史归档。

## 兼容性、限制与验证

| 项目 | 状态 |
| --- | --- |
| V5 单台 Watch S3 真机读取 8 条录音、拉取副本 | 已验证，8 个文件尺寸与源一致；用户确认可播放 |
| V7 模拟的扫描、单条/批量、续传、清理、冲突保护 | 已通过开发端合成数据测试 |
| V7 EasyFace V4.51 编译、固定 ID 包头修改 | 用户本机已验证 |
| V7 Watch S3 真机测试 | 项目作者已完成真机测试；具体跨固件兼容范围仍需独立验证 |
| 其他型号、地区、固件 | 未验证 |

- 每条录音限制 4 MiB；每批新增复制数据限制 8 MiB；索引最多 256 条、64 KiB。
- 大文件、多录音、存储不足、源文件变化、格式不符等情况下可能中止或跳过，不建议强行绕过保护。
- 本项目依赖特定设备的录音索引格式及本地日志拉取行为，并非官方导出接口；固件更新后可能失效。
- V7 仍使用 V6 副本命名规则，可核验清理符合规则的 V6/V7 副本。V5 副本须由 V5 工具单独清理。
- Adler32 用于检测数据错误，不是密码学完整性证明。

详见 [完整使用说明](docs/使用说明.md) 及 [真机测试清单](docs/TESTING.md)。

## 项目结构

```text
RecorderUniversal.fprj        EasyFace 工程
app/lua/main.lua               表盘 Lua 程序（V7 CN）
images/preview.png            编译使用的 464×464 预览图
PC/Verify-and-recover.html    本地录音恢复工具
tools/Build-FixedId.ps1        固定 ID 编译脚本
docs/images/                  透明圆形演示图
docs/使用说明.md               详细操作与隐私注意事项
docs/TESTING.md                验证范围和真机检查清单
CHANGELOG.md                  开发历程
```

## 反馈

欢迎在 Issues 中提供设备型号、地区版本、固件、操作步骤和不含隐私的错误提示截图。**请勿上传录音文件、完整设备日志、账号信息或设备唯一标识。**

本项目为独立第三方工具，与 Xiaomi、小米及 AstroBox 官方无隶属关系。历史版本说明见 [CHANGELOG](CHANGELOG.md)。当前尚未指定转载或修改授权许可证。
