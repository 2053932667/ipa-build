# ZoomFuel iOS

长安马自达 EZ-60（`net.neet.zoom` 0.1.55）的第三方 iOS 客户端。功能面按 APK 逐个页面对齐：4 个 Tab（爱车 / 场景 / 能量 / 我）+ 全部 33 条云端车控，图片素材直接取自 APK 资源。

> 只服务本人车辆。所有请求走的仍是官方两个域名，加密与签名逻辑完全照抄 APK。

## 目录

```
ZoomFuel/
├── App/            入口 + 全局状态（AppState：会话/车况/场景/提示）
├── Core/           Identity(设备号) · Credentials(本地会话) · JSON · RSATool · Signer · ApiClient
├── Models/         VehicleSnapshot(车况口径) · ControlCommand(33 条) · Paint(8 车漆) · ZoomScene
├── Services/       Auth(登录/换 token) · Vehicle · Control(三步加密下发+轮询) · Community(积分签到活动)
├── Design/         Theme：近黑底 + 魂动红，卡片/按钮/长按条/Toast/StatPill/列表行
├── UI/             Login · RootTab · Car · Climate · ControlAll · Guard · Scene · Energy · Me + 子页
├── Assets.xcassets 8 张车漆渲染图 + 2 张线稿（APK 原始 PNG，透明底）
├── _legacy/        旧版 17 个文件，不参与编译
└── project.yml     XcodeGen 工程描述
```

## 构建

本机（Windows）没有 Swift 工具链，必须靠 GitHub Actions 的 mac 机或一台 Mac 编译。

走 **Actions + Sideloadly** 的完整步骤见上一级目录的 `BUILD-IPA.md`，简版：

```bash
brew install xcodegen
xcodegen generate          # 在仓库根目录跑，project.yml 在根上
open ZoomFuel.xcodeproj
```

推送到 `main` 会自动跑 `.github/workflows/build-ipa.yml`，产出未签名 `ZoomFuel-unsigned.ipa` 作为 Artifact。真机运行需要把 Bundle ID 改成唯一的（Sideloadly 会自动改），个人免费账号 7 天重签一次。

## 与 APK 的差异（都是接口层面没数据，不是没写）

| APK 功能 | 这里 | 原因 |
| --- | --- | --- |
| 蓝牙数字钥匙 | 不做 | `carSecret` 为 null，钥匙未开通；BLE 通道无法验证 |
| 桌面小组件 | 不做 | 需要 App Group 与主 App 联合签名 |
| 门店/保养预约 | 不做 | 走小程序，APK 只是 WebView |
| 哨兵事件回放 | 只做开关与灵敏度 | 事件存本地 Room，云端无查询接口 |
| 行程/用车月报 | 只显示累计里程 | 同上，按次行程无接口 |
| 报警位/故障码 | 显示说明 + 胎压阈值告警 | `car/data` 242 字段里没有这两项 |
| 充电上限 | 置灰并提示不支持 | 实测 2007 超时，本车型不支持 |
| 会员日报名 | 只读详情 | 表单字段随活动变化，运行时才有 |

## 已实测的口径（不要改）

- 前除霜 `frontDefrostStatus`：**2=开，1=关**
- 空气净化 `airPurifierStatus`：**0=开，1=关**
- 方向盘加热 `steeringWheelHeating`：**0=开，1=关**
- 座椅 `lfSeatStatus`/`rfSeatStatus`：0 关、1~3 档，车况回 `6` 表示关
- 设备号必须 16 位：32 位会让密文超 190 字节，直接 40008
- 两条指令间隔 ≥3.5 秒，否则 `999`
- 回执 `Completed` 成功、`Runing`（服务端拼错）进行中、`1015` 幂等
- 油量升数 = `(percentage * 45 + 50) / 100`，油箱硬编码 45L