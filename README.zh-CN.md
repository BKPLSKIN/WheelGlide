# WheelGlide

[English](README.md) | 简体中文

**原生 macOS（14.0+）外接鼠标离散滚轮平滑、X/Y 双轴独立方向反转与按设备预设工具 —— 与触控板零冲突、8KHz 窄事件订阅、相位协议可验证，同时提供纯值类型可复用的 `WheelGlideCore` SwiftPM 核心库。**

`WheelGlide` 专注于解决 macOS 双输入设备混用（内置触控板 / Magic Mouse + 外接有线 / 2.4GHz / 蓝牙离散滚轮鼠标）时的核心割裂痛点：

- **X / Y 双轴独立方向反转（与触控板零冲突）**：保持系统「自然滚动」开启，**内置触控板与 Magic Mouse 100% 原样透传不受影响**；支持分别控制**「反转垂直滚轮方向」**（`Shift + 垂直滚轮` 横移同样智能跟随此方向）与**「反转水平滚轮（拇指轮）方向」**（默认关闭，适配罗技 MX Master 等独立横滚轮）。双设备交替触碰瞬间自动封口旧合成惯性，绝不串扰。
- **免额外权限的 Per-Device（`VID:PID`）独立配置与主流鼠标预设库（`v1.1`）**：无需申请侵入式「输入监控（Input Monitoring）」权限、不强开 `IOHIDDeviceOpen`，即可为每只外接鼠标（`vvvv:pppp`）定制独立平滑模式、速度、步长倍率与物理开关，并内置 **罗技 MX Master / MX Anywhere / Logitech G**、**Razer**、**Keychron** 与 **轨迹球** 等一键预设；多只不同配置的外接鼠标并存时安全回退全局默认，并支持一键指定生效鼠标（`pinnedDeviceKey`）。
- **MagSpeed 无极飞轮自适应短阻尼与手指按停急刹（`v1.1`）**：采用抗蓝牙合包分簇测频与迟滞状态机，自动区分普通 3–6 格棘轮拨动与罗技 MagSpeed 等高速自由飞轮——高速飞轮态下平滑收紧阻尼尾迹并在手指按停 `<50ms` 内利落收敛闭合，彻底消除“物理飞轮 + 软件长惯性”叠加导致的停手过冲。
- **面向 8000Hz 高回报率鼠标的窄事件订阅与帧门合帧**：底层 `CGEventTap` 仅订阅 `.scrollWheel` 与可选鼠标侧键（`otherMouseDown` / `otherMouseUp`），**绝不监听任何指针移动（`mouseMoved`）或拖拽（`leftMouseDragged`）事件**；同半帧窗口内的高频脉冲自动合成为显示器刷新率对齐的二维平滑帧，静止或休眠时定时器完全释放。
- **零隐私泄漏 3 秒排障轨迹录制与确定性回放（`v1.1`）**：右侧实时监视器支持一键录制 3 秒排障轨迹（可直接复制脱敏 JSON 用于 GitHub Issue 或保存 `.json` 文件），命令行亦支持 `--record-trace` 跨进程委托录制；底层采用预分配定长环形缓冲零堆分配采集，**100% 不含任何文件路径、用户名、Bundle ID、窗口标题、光标绝对坐标或序列号**，并配套 `ScrollTraceReplayer` 校验相位闭合与像素守恒。

---

## `v1.1.0` 核心升级亮点

1. **双轴独立通道与统一相位协调器**：垂直（`Axis1`）与水平（`Axis2`）拥有完全独立的动画曲线、拨速/飞轮分析器与亚像素累加器；支持单轴反向独立急停（不误伤正交活跃轴）与跨轴惯性重入（`catchOtherAxis`，规避 Chromium Mac 方向锁死）。
2. **Per-Device 按设备覆盖与厂牌预设菜单**：偏好设置与菜单栏新增直观的 **「配置作用范围」** 切换器（全局默认 vs 各连接外接鼠标）、型号预设自动推荐、罗技 Bolt / Unifying 接收器手动选型提示及多鼠标并存锁定。
3. **无极飞轮自适应短阻尼**：高速飞轮连续几何压缩时间常数 + 手指按停急刹（`<50ms` 收尾），兼顾 3–6 格短拨丝滑感与无极飞轮指哪停哪的精准度。
4. **3 秒脱敏事件轨迹录制导出**：GUI 面板与 CLI `--record-trace` 单实例 IPC 录制，支持确定性离线回放与七大物理/相位不变量断言。

---

## 硬件与环境支持矩阵

| 外设类型 / 使用场景 | 支持状态 | 行为机制与注意事项 |
| :--- | :--- | :--- |
| **USB / 2.4GHz 外接鼠标（125Hz – 8000Hz）** | **完整支持** | 拦截离散滚轮刻度并执行平滑插值与独立方向反转；绝不拦截鼠标移动/拖拽。 |
| **蓝牙 BLE 鼠标（90Hz – 125Hz）** | **完整支持** | 硬件事件时间戳配合分簇防突发测频，消除蓝牙连接间隔合并发包导致的慢拨误加速或误入飞轮态。 |
| **内置触控板 & Apple Magic Mouse** | **原生透传** | 携带连续相位特征的手势流原样放行，完整保留原生自然滚动、双指缩放与橡皮筋回弹。 |
| **Logitech MX Master / Anywhere 系列（MagSpeed + 拇指横轮）** | **完整支持（含共存要求）** | 支持水平拇指轮独立反转 + **无极飞轮自适应短阻尼** + 一键套用 MX 预设（若经 Bolt / Unifying 接收器接入，可在预设菜单手动点选 MX 预设）。**若安装了 Logi Options+，请务必在其中关闭「平滑滚动」**（详见下方[共存提示](#第三方滚轮工具共存提示)）。 |
| **多键轨迹球（斜向双轴离散刻度）** | **完整支持** | 双轴 `isContinuous == 0` 离散刻度走独立 X/Y 通道；内置轨迹球预设默认关闭飞轮自适应以防滚轮环高频误触发。 |
| **按设备（`VID:PID`）独立滚轮配置** | **支持（`v1.1+`）** | 免输入监控权限按 `vvvv:pppp` 保存设备级覆盖，单鼠自动匹配，多鼠差异时支持手动锁定优先设备；任意键盘宏改键仍不在本项目目标范围内。 |

---

## 三种滚动模式与修饰键增强

| 模式名称 | 配置枚举值 | 运动学特征 | 适用场景 |
| :--- | :--- | :--- | :--- |
| **即时步进** | `linear` | 剥离系统非线性跳变加速，按拨速曲线即时输出清晰步长，零惯性尾迹 | 终端翻页、大型表格逐格定位、电竞棘轮鼠标 |
| **常规顺滑** | `smoothRegular` | 短时间常数粘性指数衰减（$\tau = 45\text{ms}, T = 160\text{ms}$），跟手利落 | 代码编辑、轨迹球、跨应用高频日常办公 |
| **阻尼惯性** *(默认)* | `smoothHigh` | 舒展阻尼惯性曲线（$\tau = 85\text{ms}, T = 320\text{ms}$），支持同向动量衔接、无极飞轮自适应收紧与反向一格瞬间急停 | 120Hz ProMotion 高刷屏长文档阅读、网页浏览与 MX Master 系列 |

**修饰键与侧键增强能力**：
- `Shift + 垂直滚轮`：映射为水平横向滚动（极性跟随垂直主滚轮方向设置）
- `Option + 滚轮`：临时切入像素级超小步幅微调
- `Control + 滚轮`：按当前指针所在屏幕逻辑高度执行半屏快滚
- `Command + 垂直滚轮`：发送标准应用缩放快捷键（`⌘+` / `⌘-`）
- **鼠标侧键（Button 4 / 5）**：内置按下/抬起成对状态追踪，仅对显式验证白名单应用映射快捷键（Finder / Safari / 系统设置 / App Store / 预览 发送 `⌘[` / `⌘]`；备忘录 / 无边记发送 `⌥⌘[` / `⌥⌘]`；Xcode 发送代码导航后退/前进 `⌃⌘←` / `⌃⌘→`），Chrome / VS Code 等其余应用一律安全原样放行。

---

## 环境要求与源码编译说明

- **macOS 14.0 Sonoma** 或更高版本（同时支持 Apple Silicon 与 Intel 架构）
- **Xcode 16+** / **Swift 6.0+** 工具链

### 1. 运行单元测试套件
```bash
swift test -Xswiftc -warnings-as-errors
```

### 2. 从源码打包 `.app` 应用（默认零证书开箱即编）
无需付费 Apple Developer 账号，克隆仓库后即可直接用默认 `adhoc` 模式打包：
```bash
# 快速编译当前本机架构 -> dist/WheelGlide.app
./scripts/build_app.sh

# 编译 Universal 双架构通用包 (arm64 + x86_64) -> dist/WheelGlide.app
./scripts/build_app.sh --universal
```

`scripts/build_app.sh` 内置 `-file-prefix-map` 编译路径重映射、`strip -x` 局部调试符号剥离以及签名前 Mach-O 字节级扫描门禁，从构建机制上确保不会将任何本机 `/Users/` 私有路径打入二进制产物。

**可选打包与运行环境变量**：
- `SIGN_MODE=adhoc|development|distribution`（默认 `adhoc`）
- `WHEELGLIDE_VERSION=1.1.0`（覆盖应用包版本号 `CFBundleShortVersionString`）
- `WHEELGLIDE_BUILD_NUMBER=2`（覆盖构建号 `CFBundleVersion`）
- `WHEELGLIDE_BUNDLE_ID=io.github.wheelglide.app`（可按需指定自有反向域名标识）
- `WHEELGLIDE_SCRATCH_PATH=/path/to/scratch`（自定义 SwiftPM 编译缓存目录）
- `WHEELGLIDE_LANG=zh-Hans|en`（显式覆盖运行时界面与 CLI 语言）
- `SIGN_IDENTITY="..."`（在 `development` / `distribution` 模式下显式指定签名证书名称）

---

## 首次打开、Gatekeeper 指引与辅助功能（TCC）说明

### 1. 移入 `/Applications` 与无公证首次打开指引（macOS 14 / 15+）
社区自编译包或未付费公证的构建包不含 Apple Notary 公证票据：
1. **请先将 `WheelGlide.app` 拖入 `/Applications`（应用程序）文件夹后再启动**。若直接在「下载」目录双击未公证应用，macOS Gatekeeper 会将其挂载至 `AppTranslocation` 随机只读临时路径运行，导致每次重启后辅助功能权限与登录自启失效（若检测到临时路径运行，应用内会自动弹出告警提示）。
2. **macOS 15 Sequoia 及更高版本**已取消传统的“按住 Control 右键点击 -> 打开”绕过入口。首次打开若遇拦截：
   - 先尝试打开一次，随后前往 **「系统设置 -> 隐私与安全性」** 滑至底部安全性区域点击 **「仍要打开」**；或者
   - 对自行编译或确认安全的本地应用包，在终端移除隔离扩展属性：
     ```bash
     xattr -dr com.apple.quarantine /Applications/WheelGlide.app
     open -a /Applications/WheelGlide.app
     ```

### 2. 辅助功能（TCC）权限与重编升级说明
拦截并合成全局外接鼠标滚轮事件需要在 **「系统设置 -> 隐私与安全性 -> 辅助功能」** 中开启授权：
- 开启授权后无需重启应用，菜单栏图标将自动切换为运行态并立即激活引擎。
- **关于重新编译升级与 TCC 权限延续的客观说明**：macOS `tccd` 通过代码签名的 Designated Requirement 校验应用身份。若使用默认的 `SIGN_MODE=adhoc`（`-`）无证书签名，每次重新编译生成的代码哈希都会改变，覆盖旧包后即使系统设置里的开关看似开启，内核仍可能拒绝旧授权记录：
  - 可在应用 **「偏好设置 -> 权限与本地重编排障」** 折叠区中点击 **「仅重置当前应用的辅助功能授权记录」**（该操作严格限定仅重置当前 Bundle ID，**绝不会影响本机其他软件的辅助功能权限**），随后重新勾选即可；
  - 若你在本机经常拉取源码自编译升级，建议配置固定的本地代码签名证书或使用 `SIGN_MODE=development` 构建，以在升级间保持签名身份一致。

---

## 第三方滚轮工具共存提示

偏好设置窗口会自动检测本机正在运行的同类滚轮工具（`LinearMouse`、`Mos`、`Scroll Reverser`、`Logi Options+` 等）并给出共存建议：

- **Logi Options+**：请在 Logi Options+ 中**关闭「平滑滚动（Smooth Scrolling）」**。开启该选项后，Logi Options+ 会将鼠标刻度转换为携带连续标志（`isContinuous != 0`）的事件发出，`WheelGlide` 为保护触控板体验会将其识别为连续手势流原样放行，从而导致独立反转与阻尼曲线无法生效。
- **LinearMouse / Mos / Scroll Reverser**：同机运行时请关闭针对同一外接鼠标的平滑滚动或方向反转功能，避免两个 `CGEventTap` 重复翻转方向或叠加滚动步幅。

---

## 命令行诊断与 3 秒脱敏轨迹录制（CLI）

内置免 GUI 命令行诊断与排障轨迹录制能力（当后台常驻实例在线时，`--record-trace` 会自动通过跨进程 IPC 委托常驻实例采样，绝不双开第二个 `CGEventTap`）：

```bash
# 输出人类可读的硬件、按设备生效配置、登录自启与冲突检测摘要（默认自动脱敏）
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --diagnose

# 输出结构化 JSON 诊断报告（默认自动脱敏）
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --json

# 录制 3 秒零隐私滚轮事件排障轨迹（可直接附于 GitHub Issue，支持输出到标准输出或指定文件）
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --record-trace --output ~/Desktop/wheelglide-trace.json

# 本机深度排障：传入 --full 展开未脱敏的完整文件路径
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --diagnose --full

# 查看全部命令行参数说明
/Applications/WheelGlide.app/Contents/MacOS/WheelGlide --help
```

配置文件默认以原子 JSON 存储于 `~/Library/Application Support/WheelGlide/config.json`（完整向后兼容 `v1.0.0` 旧版配置；遇到损坏 JSON 时会在首次保存前自动创建 `config.corrupt.*.json` 备份）。

---

## 作为 SwiftPM 库复用 `WheelGlideCore`

`WheelGlideCore` 不依赖任何 GUI 窗口组件，可直接将双轴状态机、按设备解析器与轨迹回放器集成进你的 macOS 14+ Swift 项目中：

```swift
// Package.swift
dependencies: [
    .package(url: "https://github.com/BKPLSKIN/WheelGlide.git", from: "1.1.0")
],
targets: [
    .target(
        name: "YourTarget",
        dependencies: [
            .product(name: "WheelGlideCore", package: "WheelGlide")
        ]
    )
]
```

关于拨速估计器、Michaelis-Menten 饱和步幅曲线、粘性指数衰减运动学与 MagSpeed 自由飞轮自适应短阻尼的完整数学推导与参数标定依据，请参阅 [`docs/PHYSICS_MODEL.md`](docs/PHYSICS_MODEL.md)。

---

## 开源许可

本项目基于 [MIT License](LICENSE) 开源发布。
