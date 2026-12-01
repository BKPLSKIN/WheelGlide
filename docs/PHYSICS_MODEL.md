# WheelGlideCore First-Principles Wheel Kinematics & Physics Model
# WheelGlideCore 第一性原理滚轮运动学与物理模型推导

This document specifies the clean-room, first-principles mathematical model implemented in [`Sources/WheelGlideCore/ScrollPhysics.swift`](../Sources/WheelGlideCore/ScrollPhysics.swift), [`Sources/WheelGlideCore/ScrollStateMachine.swift`](../Sources/WheelGlideCore/ScrollStateMachine.swift), and [`Sources/WheelGlideCore/SubPixelAccumulator.swift`](../Sources/WheelGlideCore/SubPixelAccumulator.swift).

本文档公开说明 `WheelGlideCore` 自研第一性原理物理引擎的完整数学建模、微分方程解析解、边界不变量及参数选择依据。整个引擎将**空间步幅映射（Spatial Step Mapping）**与**时间粘性衰减（Temporal Viscous Decay）**正交解耦，不含任何经验多分支查找表。

---

## 1. Design Goals & Orthogonal Architecture / 设计目标与正交架构

macOS applies a non-linear acceleration curve to discrete mouse wheel notches (`isContinuous == 0`): slow single notches can be truncated to `lineDelta = 0` (`pointDelta = ±1`), whereas rapid flicks are amplified non-deterministically. Meanwhile, Bluetooth Low Energy (BLE) mice coalesce multiple wheel reports into a single connection interval (`7.5 ms – 15 ms`), and free-spinning magnetic wheels (e.g., Logitech MagSpeed) can emit `>100` notches per second.

`WheelGlideCore` decomposes discrete wheel processing into four orthogonal, provably bounded stages:

1. **Hardware-Timestamp EWMA Velocity Estimator (`TickRateAnalyzer`)** — Estimates notch rate $\hat{v}_k$ from hardware `CGEvent.timestamp` with BLE burst clamping.
2. **Michaelis–Menten Saturating Step Curve (`ScrollSensitivityModel`)** — Maps $\hat{v}_k \mapsto \Delta D_k$ with exact baseline steps at rest and bounded asymptotic saturation at high speed.
3. **Viewport-Bounded Impulse Accumulation (`2.5 × Viewport`)** — Caps pending pixel budget to prevent runaway free-spin overshoot.
4. **Analytical Viscous Exponential Decay (`ViscousDampingCurve`) + Biased Sub-Pixel Conservation (`SubPixelAccumulator`)** — Advances position along a single closed-form ODE solution while guaranteeing exact integer pixel conservation across frames.

---

## 2. Stage 1: Hardware-Timestamp EWMA Velocity Estimator / 硬件时间戳指数加权拨速估计器

### 2.1 Why Hardware `CGEvent.timestamp` Matters / 为什么必须采用硬件时间戳
User-space event tap callbacks can wake up late or receive multiple BLE HID reports queued within a single radio connection event. Using user-space arrival time (`clock_gettime`) creates artificial $\Delta t \to 0$ spikes. Therefore, `ScrollEventTapRuntime` extracts the hardware nanosecond timestamp directly from Quartz:

$$t_k = \text{CGEvent.timestamp}_k \times 10^{-9}\ \text{s}$$

### 2.2 Recurrence Relation / 递推滤波方程
Given consecutive ticks in the same direction with raw interval $\Delta t_{\text{raw}} = t_k - t_{k-1}$:

1. **Rest / New Gesture Reset ($\Delta t_{\text{raw}} > T_{\text{reset}} = 180\text{ ms}$ or direction reversal)**:
   Human finger repositioning or deliberate single-notch stepping occurs at intervals above `180 ms` ($\approx 5.56\text{ Hz}$). On the first notch of a burst (or upon reversing sign), the smoothed velocity resets to zero:
   $$\hat{v}_0 = 0\text{ ticks/s}$$
   This guarantees that every isolated single notch produces the **exact** baseline step $s(0) = s_{\text{base}}$ without residual acceleration.

2. **BLE Burst Floor ($\Delta t_{\min} = 8\text{ ms}$) & EWMA Smoothing ($0 \le \Delta t_{\text{raw}} \le 180\text{ ms}$)**:
   Standard BLE mouse connection intervals lie between `7.5 ms` and `15 ms` (`66–133 Hz`). Clamping the inter-arrival interval at $\Delta t_{\min} = 8\text{ ms}$ bounds instantaneous rate to $v_{\max} = 125\text{ ticks/s}$:
   $$\Delta t_k = \max(\Delta t_{\text{raw}},\; 0.008\text{ s}), \qquad v_k = \frac{1}{\Delta t_k}$$
   An Exponentially Weighted Moving Average (EWMA) with $\alpha = 0.45$ updates the velocity state in $O(1)$ space with zero buffer allocations:
   $$\hat{v}_k = \alpha v_k + (1 - \alpha)\hat{v}_{k-1} = 0.45\,v_k + 0.55\,\hat{v}_{k-1}$$

   - **Single BLE coalesced pair suppression**: Even if two packets arrive back-to-back ($\Delta t_{\text{raw}} < 1\text{ ms} \implies v_1 = 125$), $\hat{v}_1 = 0.45 \times 125 + 0.55 \times 0 = 56.25\text{ ticks/s}$, preventing sudden single-burst jumps while still converging exponentially within 4–5 sustained ticks.

---

## 3. Stage 2: Michaelis–Menten Saturating Step Model / 米氏动力学饱和步幅模型

### 3.1 Closed-Form Response Function / 响应方程
Instead of a 2D lookup table coupling scroll mode and speed preset, spatial step size depends **solely** on `ScrollSpeedPreset` via a first-order saturating receptor (Michaelis–Menten / Hill $n=1$) curve:

$$s(\hat{v}) = s_{\text{base}} + s_{\text{gain}} \cdot \frac{\hat{v}}{\hat{v} + v_{\text{half}}}$$

Key properties:
- **Deterministic single-notch step**: $s(0) = s_{\text{base}}$.
- **Interpretable half-saturation speed**: At $\hat{v} = v_{\text{half}}$, $s(v_{\text{half}}) = s_{\text{base}} + \tfrac{1}{2} s_{\text{gain}}$.
- **Strict concavity & boundedness**: $\frac{\mathrm{d}s}{\mathrm{d}\hat{v}} > 0$, $\frac{\mathrm{d}^2 s}{\mathrm{d}\hat{v}^2} < 0$, and $\lim_{\hat{v}\to\infty} s(\hat{v}) = s_{\text{base}} + s_{\text{gain}} < \infty$.

### 3.2 Rationale for Baseline Parameters / 参数设计依据
Typography on macOS uses `16–24 pt` line heights in browsers, terminals, and IDEs:

| Preset (`ScrollSpeedPreset`) | Baseline $s_{\text{base}}$ | Saturation Gain $s_{\text{gain}}$ | Half-Speed $v_{\text{half}}$ | Asymptotic Cap $s_{\infty}$ | Physical Meaning / 物理与排版依据 |
| :--- | :---: | :---: | :---: | :---: | :--- |
| `low` (低速) | `24 px` | `48 px` | `28 ticks/s` | `72 px` | ~1 text line per single notch |
| `medium` (中速) | `36 px` | `84 px` | `28 ticks/s` | `120 px` | ~1.5–2 text lines per single notch |
| `high` (高速) | `52 px` | `128 px` | `28 ticks/s` | `180 px` | ~2.5–3 text lines per single notch |

- **Precise Low-Speed Option (`preciseLowSpeed = true`)**: Halves $s_{\text{base}}$ (`12 / 18 / 26 px`) and raises $v_{\text{half}}$ from `28` to `42 ticks/s`, flattening the low-velocity slope for pixel-accurate inspection while retaining full high-speed reach.
- **User Multiplier (`stepSizeMultiplier`)**: Scales $s(\hat{v})$ linearly within $[0.1, 10.0]$.
- **Optional Consecutive-Swipe Momentum (`fastScrollFlywheel`)**: **Disabled by default (`false`)** so free-spinning wheels never trigger runaway secondary acceleration. When explicitly enabled by users with ratcheted wheels, consecutive high-speed swipes ($n \ge 1$ within a `180–500 ms` finger-reposition pause) apply a gentle, strictly bounded linear factor:
  $$M(n) = \min(1.0 + 0.40\,n,\; 3.0)$$

---

## 4. Stage 3:Analytical Viscous Exponential Decay / 解析粘性指数衰减运动学方程

### 4.1 Derivation from Viscous Fluid Drag / 线性粘性阻尼微分方程推导
Consider an inertialess or light slider moving through a linear Newtonian viscous medium:

$$m \frac{\mathrm{d}^2 x}{\mathrm{d}t^2} + c \frac{\mathrm{d}x}{\mathrm{d}t} = 0 \quad\Longrightarrow\quad \frac{\mathrm{d}v}{\mathrm{d}t} = -\frac{1}{\tau} v(t), \quad \tau = \frac{m}{c} > 0$$

Integrating velocity $v(t) = v_0 e^{-t/\tau}$ from $0$ to $t$ and enforcing exact boundary conditions $x(0) = 0$ and $x(T) = D$ over a finite horizon $T > 0$ yields a **single, branch-free analytical equation**:

$$x(t) = D \cdot \frac{1 - e^{-t/\tau}}{1 - e^{-T/\tau}}, \qquad t \in [0, T]$$

with analytical instantaneous velocity:

$$v(t) = \frac{\mathrm{d}x}{\mathrm{d}t} = \frac{D}{\tau \left(1 - e^{-T/\tau}\right)} e^{-t/\tau}$$

### 4.2 Temporal Mode Constants / 时间常数设定

| Mode (`ScrollMode`) | Time Constant $\tau$ | Horizon $T$ | Ratio $T/\tau$ | Terminal Velocity Ratio $v(T)/v(0)$ | Behavior / 运动学特性 |
| :--- | :---: | :---: | :---: | :---: | :--- |
| `linear` (即时步进 / Crisp Steps) | — | `0 ms` | — | — | Immediate single-packet discrete emission |
| `smoothRegular` (常规顺滑 / Smooth) | `45 ms` | `160 ms` | `3.56` | `2.85%` | Fast, crisp convergence with zero coasting lag |
| `smoothHigh` (阻尼惯性 / Damped Inertia) | `85 ms` | `320 ms` | `3.76` | `2.32%` | Fluid viscous glide; transitions cleanly from `CGScrollPhase` ($t \le 120\text{ ms}$) to `CGMomentumScrollPhase` ($120\text{ ms} < t \le 320\text{ ms}$) |

Because $T$ is fixed (`160 ms` or `320 ms`), motion **always settles within 0.32 seconds after the last physical wheel notch**, completely eliminating multi-second phantom coasting.

---

## 5. Stage 4: Free-Spin Clamp, Dual-Axis Orthogonality & Sub-Pixel Conservation / 防暴冲硬上限、双轴正交与亚像素守恒

1. **Free-Spin Viewport Clamp (`2.5 × Viewport`)**:
   Whenever a new discrete tick arrives while an animation channel has unemitted remainder $R = D_{\text{prev}} - E_{\text{prev}}$, the updated target budget is strictly clamped:
   $$D_{\text{new}} = \min\!\Big(R + \Delta D_k,\; \lfloor 2.5 \times L_{\text{viewport}} \rfloor\Big)$$
   On a `1080 pt` vertical display, pending scroll distance can never exceed `2,700 px`, preventing Logitech MX Master MagSpeed free-spin bursts from accumulating tens of thousands of pixels.

2. **Orthogonal Dual-Axis Channels & Unified Wire-Phase Coordinator (`v1.1.0`)**:
   Vertical (`Axis 1`) and Horizontal (`Axis 2`) discrete deltas maintain completely independent velocity estimators, free-spin detectors, viscous curves, accrued floating-point progress, and sub-pixel accumulators (`IndependentAxisChannel`), while sharing a single compile-time mutually exclusive Quartz phase stream (`SyntheticFramePhase`: `unphased | gesture(GesturePhase) | momentum(MomentumPhase)`):
   - **Physical-Source Polarity**: Pure `Axis 1` obeys `invertMouseScroll`; native horizontal `Axis 2` (thumbwheels / tilt wheels) obeys `invertHorizontalScroll` (default `false`); `Shift + pure Axis 1 -> X` inherits `invertMouseScroll` because the user's finger actuates the vertical primary wheel, then strips `Shift`.
   - **Cross-Axis Momentum Catch (`catchOtherAxis`)**: When axis $A$ is coasting in `CGMomentumScrollPhase` and axis $B$ receives a fresh discrete notch, the engine emits `(0, 0, MomentumEnd)` to terminate the prior momentum, truncates and resets axis $A$'s remaining coasting tail (accounting it in `totalDroppedSignedPixels`), and immediately opens `Began` on axis $B$ (while under `.carry` or active gesture superposition, an untouched axis's `isFirstStepInCycle` flag is never mutated, eliminating premature `1 px` rounding jumps).
   - **Per-Axis Independent Reverse Brake**: Reversing axis $A$ while axis $B$ remains active (e.g., `[Y-, X+]`) brakes and clears only axis $A$ while preserving axis $B$'s curve and phase seamlessly; full closure (`Ended/MomentumEnd -> mayBegin -> cancelled`) is emitted only when no active axis survives.
   - **Shared Half-Frame Coalescing Gate (`minImmediateInterval = 0.5 / Hz`) & Exact Accrual Conservation**: Rapid inputs and early timer wakes arriving within `< 0.5 / Hz` of the previous motion packet share `nextAllowedMotionTimestamp`; throttled inputs accrue exact elapsed curve displacement $p(t) - p_{\text{last}}$ into `pendingEarnedFloat` and retarget from $t$ without advancing an extra `1 / Hz` frame, coalescing dense multi-axis ticks into a single 2D `(dy, dx, Changed)` packet while preserving the exact invariant (with cross-display viewport shrinkage explicitly recorded in `totalDroppedSignedPixels`):
     $$D_{\text{curve}}(t) - p_{\text{last}} + E_{\text{earned}} + r_{\text{subpixel}} \equiv R_{\text{remainingInt}}$$

3. **Exact Integer Conservation, `1 px` Micro-Step Closure & Monotonicity Invariants**:
   - **Monotonic Curve Sampling**: Even under non-monotonic frame timestamps, sampled curve progress enforces $p_n = \min(D, \max(p_{n-1}, x(t_n)))$, preventing backward steps or overshoot.
   - **Biased First-Frame + Residual Accumulation**: `SubPixelAccumulator` rounds the first step of an impulse away from zero (`ceil` / `floor`) for zero-latency visual response, rounds intermediate frames toward zero (skipping `0 px` frames so `Began/Changed` never zero out host scroll velocity), and flushes exact remaining integer budget at $t \ge T$ so $\sum_n \Delta y_n \equiv D$ with **zero pixel error**.
   - **Guaranteed Wire-Phase Closure**: Frame stepping stays armed whenever `wirePhase != .idle`, ensuring even a single `1 px` micro-step (`Option` precise mode at `0.1x` multiplier) whose entire integer budget is emitted on `Began` cleanly closes with `Ended -> mayBegin -> cancelled` on the very next tick.

---

## 6. Stage 5: MagSpeed Free-Spin Adaptive Short Damping & Finger-Catch Brake / 自由飞轮分簇识别、几何压缩短阻尼与手指按停急刹 (`v1.1.0`)

Electromagnetic free-spinning wheels (such as Logitech MX Master / MX Anywhere MagSpeed) already possess physical rotational inertia. Applying a fixed `320 ms` software tail on top of `80–200 ticks/s` hardware spin creates "double inertia" (`600–900 px` of residual software backlog after the wheel physically stops).

### 6.1 Anti-BLE Coalescing Clustered Rate Estimator & Hysteresis / 抗蓝牙 15ms 合包分簇测频与迟滞状态机
BLE connection intervals (`7.5–15 ms`) frequently deliver 2–3 queued reports within `< 2 ms`. `FreeSpinDetector` merges ticks arriving within `2 ms` of a cluster's head into a single delivery cluster $(b_j, m_j)$ and evaluates sustained rate only across $\ge 3$ clusters spanning $\ge 15\text{ ms}$:

$$f_{\text{cluster}} = \min\!\left(\frac{\sum_{j=0}^{k-1} m_j}{b_k - b_0},\; 400\right)\ \text{ticks/s}$$

- **Engage (`.ratchet -> .freeSpin`)**: Requires $\ge 8$ consecutive same-direction, same-source ticks, $f_{\text{cluster}} \ge 75\text{ ticks/s}$, and maximum inter-cluster gap $\le 30\text{ ms}$. Ordinary `3–6` notch flicks and multi-swipe finger repositioning (`> 30 ms` gap) **never** trigger short damping.
- **Disengage (`.freeSpin -> .ratchet`)**: Hysteresis band exits only when $f_{\text{cluster}} < 45\text{ ticks/s}$, idle gap exceeds `180 ms`, or direction reverses.

### 6.2 Positive-Parameter Geometric Curve Compression / 正参数几何平滑压缩
With smooth ramp engagement $u(t) \in [0, 1]$ and Hermite weight $w(t) = u^2(3 - 2u)$, viscous parameters compress continuously from $(\tau_0, T_0) = (85\text{ ms}, 320\text{ ms})$ to a tight tracking tail $(\tau_{\text{short}}, T_{\text{short}}) = (10\text{ ms}, 32\text{ ms})$ while suppressing consecutive-swipe multiplication and applying a $C^1$-continuous $\tanh$ velocity soft cap:

$$\tau_{\text{eff}}(w) = \tau_0 \left(\frac{10\text{ ms}}{\tau_0}\right)^w, \qquad T_{\text{eff}}(w) = T_0 \left(\frac{32\text{ ms}}{T_0}\right)^w$$

### 6.3 Adaptive Finger-Catch Stop / 手指按停自适应急刹
When the user physically grabs a spinning MagSpeed wheel, incoming ticks cease abruptly. During `.freeSpin`, each frame tick checks whether elapsed silence exceeds the frequency-adaptive catch threshold:

$$g(f) = \mathrm{clamp}\!\left(\frac{2.5}{f} + 12\text{ ms},\; 24\text{ ms},\; 48\text{ ms}\right)$$

Upon detection (if the `32 ms` short-tail horizon has not already elapsed), the channel transitions onto a bounded integer-conserving `6 ms / 16 ms` brake curve derived from $v(t)$ (recording truncated backlog in `totalDroppedSignedPixels` and resetting the free-spin ramp immediately upon completion or idle pause), bringing motion and host phases to a crisp, complete `.idle` stop within `< 50 ms` across both `60 Hz` and `120 Hz` displays (`< 45 ms` at `120 Hz`).
