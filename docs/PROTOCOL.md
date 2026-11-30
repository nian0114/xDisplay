# xDisplay 通信协议 v1

面向手机端（iOS / Android）与手表端（watchOS）的实现者。Mac 端实现位于 `src/XDisplayCore/Sources/XDisplayProtocol`，所有格式以其为准；`ProtocolTests.swift` 中的测试向量用于校验你的实现。

## 1. 角色与总览

| 角色 | 说明 |
|---|---|
| Mac | 服务端。监听局域网 WebSocket，同时作为 BLE 外设（GATT 服务器）广播 |
| 设备 | 手机或手表。局域网上是 WebSocket 客户端，蓝牙上是 BLE 中心（Central） |

Mac 作为 BLE 外设，是因为设备能自己读取与 Mac 连接的 RSSI。设备把 RSSI 通过 `prox` 消息上报，Mac 据此判定离座 / 回座。

两条通道承载**同一套加密信封与消息**，设备可以任选其一，也可以同时连接。

## 2. 局域网通道

- 服务类型 `_xdisplay._tcp`（Bonjour）。TXT 记录：`v=1`、`mac=<8 位十六进制 Mac ID>`、`name=<Mac 名称>`。
- 默认端口 8420；被占用时 Mac 改用系统分配的端口，以 Bonjour 或二维码中的端口为准。
- WebSocket：`ws://<host>:<port>/xd/v1`，使用**文本帧**，内容为 UTF-8 JSON。单条消息最大 64 KB。
- Mac 只接受来自本机和私有网段（10/8、172.16/12、192.168/16、169.254/16、IPv6 ULA / 链路本地）的连接。
- 连接 90 秒内无任何数据会被回收。设备应至少每 30 秒发送一次 `ping`，上报近场时每秒一次 `prox` 即可满足。
- iOS 需要在 Info.plist 声明 `NSBonjourServices`（`_xdisplay._tcp`）与 `NSLocalNetworkUsageDescription`。

## 3. BLE 通道

| 项 | UUID |
|---|---|
| Service | `7A1C0001-5D2E-4B8A-9C3F-0E5D1A2B3C4D` |
| 16-bit 发现 UUID（防广播溢出） | `7A1C`（完整形式 `00007A1C-0000-1000-8000-00805F9B34FB`） |
| command（写，带响应） 设备 → Mac | `7A1C0002-5D2E-4B8A-9C3F-0E5D1A2B3C4D` |
| notify（通知） Mac → 设备 | `7A1C0003-5D2E-4B8A-9C3F-0E5D1A2B3C4D` |
| info（只读，明文） | `7A1C0004-5D2E-4B8A-9C3F-0E5D1A2B3C4D` |

- 广播同时包含 16-bit 发现 UUID（`7A1C`，仅占 2 字节，确保同机存在其他 128-bit BLE 广播 App 时不被 macOS 挤入 Android 无法解析的 Overflow Area）与 128-bit Service UUID，本地名称为 `xDisplay-<Mac ID 前 4 位>`。Android 扫描应同时匹配这两个 UUID，连接后仍通过完整 Service UUID 与 `info` 特征值校验 `mac`。
- `info` 的值为 `{"v":1,"mac":"<Mac ID>"}`，连接后读取，用于确认这是「我的 Mac」。
- 链路层**不要求系统配对**（不会弹配对框）；安全完全由第 5 节的加密信封保证。
- 流程：连接 → 请求较大的 MTU → 订阅 notify → 发送 `hello`。订阅的同时 Mac 认为连接建立，取消订阅或断开则视为链路丢失。

### 分片

单次写入 / 通知受 MTU 限制，每条消息（信封 JSON 的 UTF-8 字节）拆成若干包：

```
[msgID: u8][index: u8][total: u8][payload…]      包总长 ≤ MTU 可用长度
```

- `msgID` 对每个发送方每条消息递增（模 256），`index` 从 0 开始，`total` 为总片数（1…255）。
- 接收方按 `msgID` 缓存，收齐后按 `index` 拼接。同一 `msgID` 收到 `index == 0` 表示新消息，丢弃未完成的旧残片。
- 一条消息最多 255 片、64 KB。MTU 182 时约可承载 45 KB。

## 4. 配对

首次使用通过二维码或 6 位配对码。配对码 5 分钟内有效、**只能使用一次**、错误 5 次作废。

### 二维码内容

```
xdisplay://pair?v=1&mac=<id>&name=<URL 编码名称>&host=<IPv4>&port=<port>&pk=<base64url 无填充>&code=<6 位>
```

`pk` 是 Mac 本次配对的临时 X25519 公钥（32 字节）。手动输入配对码时没有 `pk`，设备从 challenge 中取得。

### 握手（明文 JSON，通过局域网 WebSocket 进行）

1. 连接建立后，Mac 若处于配对模式立即发送：
   `{"t":"pair.challenge","v":1,"mac":{"id":"…","name":"…"},"pk":"<base64 公钥>"}`。
   **扫码配对时必须校验 `pk` 与二维码中的 `pk` 完全一致**，否则中止（防中间人）。
2. 设备生成自己的 X25519 密钥对，发送：
   ```json
   {"t":"pair.req","dev":{"id":"<设备唯一 ID，≤64 字符>","name":"<≤64 字符>","kind":"phone|watch","platform":"ios|android|watchos"},
    "pk":"<base64 设备公钥>","proof":"<base64 HMAC>"}
   ```
3. Mac 校验后回复 `{"t":"pair.ok","mac":{…},"confirm":"<base64 HMAC>"}`；失败回复 `{"t":"pair.err","code":"…","msg":"…"}`。
   错误码：`not_pairing`、`bad_proof`、`locked`、`bad_request`。
4. 设备本地计算同一密钥并校验 `confirm`，通过后保存 `secret`（放入 Keychain / Keystore）。

### 密码学（所有字符串先转 UTF-8；`‖` 表示字节拼接；公钥为 32 字节原始值）

```
proof   = HMAC-SHA256(key = UTF8(code), msg = "xd-pair-v1" ‖ macPk ‖ devPk ‖ UTF8(devId))
shared  = X25519(devPrivate, macPk)                         （Mac 端为 X25519(macPrivate, devPk)）
secret  = HKDF-SHA256(IKM = shared, salt = UTF8(code), info = UTF8("xdisplay-v1 device-key|" + devId), L = 32)
confirm = HMAC-SHA256(key = secret, msg = "xd-pair-ok" ‖ macPk ‖ devPk)
```

`pk`、`proof`、`confirm` 在 JSON 中使用**标准 Base64（带填充）**；二维码中的 `pk` 使用 base64url（无填充）。

重新配对同一个设备 ID 会覆盖旧密钥。设备可以发送 `device.unpair` 命令主动解除。

## 5. 加密信封

配对之后所有消息都封装为信封，两个方向使用不同的密钥。

```
k_d2m = HKDF-SHA256(IKM = secret, salt = 空, info = "xdisplay-v1 d2m", L = 32)   设备 → Mac
k_m2d = HKDF-SHA256(IKM = secret, salt = 空, info = "xdisplay-v1 m2d", L = 32)   Mac → 设备
```

```json
{"v":1,"dev":"<设备 ID>","ts":<Unix 毫秒>,"n":"<base64 12 字节随机数>","c":"<base64(密文 ‖ 16 字节 GCM 标签)>"}
```

- 算法：AES-256-GCM，随机数每条消息重新随机生成（**不可复用**）。
- AAD：`UTF8("xd1|" + dev + "|" + ts + "|" + 方向)`，方向为 `d2m` 或 `m2d`。
- 明文：第 6 节的 JSON 消息（UTF-8）。
- 接收方校验：`v == 1`；`|now − ts| ≤ 60 秒`；GCM 认证通过；随机数在 120 秒窗口内未出现过（防重放）。
- 时间偏差过大时，Mac 回复**明文**：`{"t":"err","code":"clock_skew","serverTime":<毫秒>}`，设备可据此校正自己的时间戳。
- 未知设备、认证失败的消息会被静默丢弃；同一连接累计 5 次无效消息会被断开。

### 测试向量

| 项 | 值 |
|---|---|
| secret | 32 字节：`00 01 02 … 1f` |
| 设备 ID | `dev-1` |
| 方向 | `d2m` |
| ts | `1700000000000` |
| 随机数 | 12 字节：`a0 a1 a2 … ab` |
| 明文 | `{"t":"ping"}` |
| 结果 `n` | `oKGio6Slpqeoqaqr` |
| 结果 `c` | `MmGNzvJWlwl5v/gk3aIp1GHv4eVz5piPjEPlcQ==` |

得到不同结果说明 HKDF 参数、AAD 或字节序有误。

### 配对测试向量

| 项 | 值 |
|---|---|
| Mac 私钥（X25519，32 字节） | `01 02 03 … 20` |
| 设备私钥（X25519，32 字节） | `21 22 23 … 40` |
| 配对码 / 设备 ID | `482913` / `dev-1` |
| macPk（base64） | `B6N8vBQgk8i3VdwbEOhstCY3StFqqFPtC9/AsrhtHHw=` |
| devPk（base64） | `WGmv9FBUlzLLqu1eXfmzCm2jHLDldCutWtShp2jxpns=` |
| proof（base64） | `viKdrgWJoadYUo0WAIOoE+UpJtAo/72odE5bI9aW44o=` |
| secret（base64） | `wV0rGkZDr/txHtj1B8cBnKEMcn5jSqF9gsvwv6wV6lc=` |
| confirm（base64） | `Xg9tXI7kvmQFUQSyhgyWWhJ0xcIxri7mfMTBGdWOmsU=` |

## 6. 消息

明文 JSON，`t` 为类型。未列出的字段忽略；未知类型会得到 `bad_request` 的 ack。

### 设备 → Mac

| t | 字段 | 说明 |
|---|---|---|
| `hello` | `app`、`channel`(`lan`/`ble`) | 建立会话，Mac 回复完整 `state` |
| `ping` | | Mac 回复 `pong` |
| `prox` | `rssi`（−120…0） | 近场上报，见第 8 节 |
| `cmd` | `id`、`a`、`p` | 命令，Mac 回复同 `id` 的 `ack` |

### Mac → 设备

| t | 字段 | 说明 |
|---|---|---|
| `state` | `s`（快照） | 状态变化时推送，`hello` / `state.get` 后立即发送 |
| `ack` | `id`、`ok`、`code?`、`err?` | 命令结果 |
| `pong` | | |

### 命令（`a` 与 `p`）

| a | p | 说明 |
|---|---|---|
| `state.get` | | 请求最新快照 |
| `display.set` | `{id, on}` | 断开 / 恢复一台外接显示器。内置屏会被拒绝 |
| `display.all` | `{on}` | 断开 / 恢复全部外接屏 |
| `awake.set` | `{on, mode?}` | 防休眠，`mode`：`forever` / `2h` / `4h` |
| `lock` | `{mode?}` | `app` / `system`，缺省跟随 Mac 偏好 |
| `unlock` | | 仅能解除应用锁；系统锁屏必须在 Mac 上用 Touch ID / 密码解锁 |
| `scene.run` | `{id}` | 执行场景，ack 表示已开始，进度见快照 `sceneRun` |
| `virtual.toggle` | `{id}` | 启用 / 禁用虚拟屏 |
| `virtual.add` | `{name?, w, h, hidpi?, hz?}` | 新建并挂载虚拟屏。`w` 640…7680、`h` 480…4320、`hz` 为 60 或 120，最多 8 个；`name` 缺省为「虚拟屏 W×H」 |
| `prox.settings` | `{prox:{automation?, autoLock?, watchProximity?, priority?, threshold?, debounce?, guardActive?, guardInput?, guardVideo?, idleTimeout?, awayAction?, returnAction?}}` | `priority`：`watch`/`phone`/`any`；`threshold` −100…−30；`debounce` 1…60；`idleTimeout` 5…300（秒）；`awayAction`：`default`/`scene:<id>`；`returnAction`：`default`/`none`/`scene:<id>` |
| `device.unpair` | | 解除本设备与这台 Mac 的配对，ack 之后连接被关闭 |

`ack.code`：`bad_request`、`not_found`、`blocked`（被安全规则或系统阻止，例如不能断开最后一块屏）、`busy`、`not_app_locked`、`failed`。

### 状态快照 `s`

```json
{"rev":12,"mac":{"id":"53f2cf28","name":"…"},
 "displays":[{"id":"<UUID>","name":"…","conn":"外接","res":"2560 × 1440 · 60Hz","builtin":false,"online":true}],
 "virtuals":[{"id":"v…","name":"…","res":"3840 × 2160","hz":60,"hidpi":true,"enabled":false}],
 "awake":{"on":false,"mode":"forever","remain":null},
 "lock":"none|app|system","lockMode":"app|system",
 "scenes":[{"id":"away","name":"AI 离座挂机","icon":"moon","shortcut":"⌥⇧A","custom":false}],
 "sceneRun":{"id":"away","index":2},
 "prox":{"automation":true,"autoLock":true,"watchProximity":true,"priority":"watch","threshold":-60,"debounce":5,
         "guardActive":true,"guardInput":true,"guardVideo":true,"idleTimeout":30,
         "awayAction":"default","returnAction":"default",
         "phase":"near|leaving|deferred|away|returning","countdown":0,"deferReason":null,
         "sensors":[{"kind":"watch","connected":true,"rssi":-46},{"kind":"phone","connected":false,"rssi":null}]}}
```

- `awake.remain` 只在状态离散变化时刷新；设备应在本地按秒倒计时。
- 防休眠剩余时间和 RSSI 的细小变化不会触发推送。

## 7. 近场联动（设备如何上报）

1. 设备通过 BLE 连接 Mac（见第 3 节），每秒读取一次该连接的 RSSI（iOS `CBPeripheral.readRSSI()`，Android `BluetoothGatt.readRemoteRssi()`）。
2. 每秒发送一条 `prox`（可经 BLE 或局域网）。Mac 把**设备自身的类型**（配对时的 `kind`）当作传感器类型，消息里不需要也不能声明。
3. Mac 的判定规则：
   - 超过 5 秒没有任何 `prox`、BLE 订阅被取消 / 断开，或上报的 `rssi` 低于离开阈值（`threshold - 10 dBm`，滞回防抖）→ 进入防抖窗口（默认 5 秒），期间重连或信号回升高于 `threshold` 则取消。
   - 窗口结束仍未恢复 → 若开启了「电脑活跃防误锁」（默认开启）且检测到 Mac 键鼠活跃（空闲时长 < `idleTimeout`，默认 30 秒）或正在播放视频（存在非本进程的防显示休眠断言），则进入 `deferred` 状态暂缓断屏与锁屏（`deferReason` 说明原因）；期间设备重连直接回到 `near`，若持续离线且恢复空闲并停止播放视频，再自动执行断屏并按设置锁屏。
   - 已离座后，失联的设备重新上报，且 RSSI **连续 3 次高于阈值**（默认 −60 dBm）→ 恢复外接屏，应用锁免密撤除。
   - 触发优先级：`watch` 时手表仍在座则忽略手机断连；`phone` 反之；`any` 任一设备离开即触发。
   - 局域网（Wi-Fi）连接断开**不算**离座，只有蓝牙与心跳才算。
4. 手表可以独立工作：直接以 BLE 中心连接 Mac，不依赖手机。

## 8. 实现注意事项

- **永远不要**复用 GCM 随机数；每条消息用安全随机数生成器。
- 密钥只放 Keychain（iOS）/ Android Keystore，不写日志、不上传。
- 配对时必须验证 `confirm`，扫码配对必须核对 `pk`。
- 命令只在用户明确操作时发送。不要在后台自动重试 `display.*`、`lock`、`scene.run`。
- 收到 `clock_skew` 后用 `serverTime` 估算偏差并修正后续时间戳，不要直接重发原消息。
- 版本：`v` 固定为 1。收到更高版本应提示用户升级，而不是尝试解析。
