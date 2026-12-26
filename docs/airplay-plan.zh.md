# Web Caster 实施方案 ｜ 先让用户选中的那一集在电视播放

2026-12-13 · 代码基线 `b668d55` · iPhone 和 Mac Catalyst → Apple TV / AirPlay 电视

> 后续变更已同时纳入 DLNA。本文中的问题分析描述 b668d55 基线，最新实现及验收范围见末节。

## 先做的产品决策

保留 WKWebView、AVPlayer、系统 AirPlay 选择器和 SwiftUI 控制条。首版只承诺可直接播放的 HLS 点播和兼容 MP4。用户在网页选片，App 显示一张“片名 · 时长 · 从 12:34 继续”的卡片和系统 AirPlay 按钮。低置信度时允许手选，技术细节放进诊断页。切走网页仍能控制播放。网站限制外放或没有可独立播放的源时明确说明，保留网页播放。

[Web Video Caster 的接收端说明](https://www.webvideocaster.com/receivers)展示了专用接收端和 DLNA 的能力差异。当前目标可先用系统 AirPlay 验证，无需安装电视 App。若以后要求手机完全退出后电视继续独立播放，再评估 tvOS 接收端和配对控制协议。只有 AirPlay 的第三方电视无法直接运行 tvOS App。

## 复现实验

iOS Simulator 和 Mac Catalyst 分别用 xcodebuild、关闭签名构建成功，模拟器包内存在 VideoDetector.js。单元测试仍是空模板。另用临时 macOS WKWebView、非持久会话、项目 Mac 分支的 iPad UA、主框架和子框架文档开始时注入仓库原脚本，观察公开页面。未登录，未使用用户 Cookie。这个环境可复查候选，不能代表 iPhone 或电视。

| 样本 | JS 上报与 DOM | 独立验证 |
|---|---|---|
| [首页](https://www.kubb.tv/) | 未选片已收到 empty2.mp4、manifest.json | 前者通过 Swift 扩展名检查，后者需 HEAD，不能断言两者均显示 |
| [想你了](https://www.kubb.tv/play/BL5xeuA2lT5) 和 [什么意思夫妇](https://www.kubb.tv/play/0x7GWFhIUyL) | 两页各有 840×473 的 m3u8、1×1 的 mp4、无源元素。正片线索来自 video.scan | 不加自定义 Referer、UA 或 Cookie，两个清单均返回 200，含 EXTINF 和 ENDLIST。AVURLAsset 均报告可播放，时长约 6354 和 6477 秒 |

**关键反例**　采样时主元素的 src 已有清单，但 currentSrc 为空、readyState 为 0、paused 为真。若规定必须触发 playing 才检测，就会丢掉这两例。反过来，看到 mp4 就展示会在首页误报。应同时接收“已选中但尚未播放”和“正在播放”两类证据。尺寸用于比较，不能写死像素或文件名。

第二轮将同一脚本发现的 HLS 原始地址传入静音 AVPlayer，关闭外部播放，约第 7 秒请求精确跳转至 600 秒。两次 seek 都返回 true，且时间继续推进。未审看内容、未人工核对音画，也没验证接收端取流、长播、切集和锁屏。地址可能随访问时间、地区、账户和设备变化。

| 页面 | AV 时长 | 跳转前 | 跳转约 2 秒后 | 最后采样 |
|---|---:|---:|---:|---:|
| 想你了 | 6477.42 s | 6.64 s | 601.76 s | 608.97 s |
| 什么意思夫妇 | 6354.43 s | 6.87 s | 601.89 s | 609.28 s |

## 根因与修改顺序

### 1　把候选关联到网页里的播放器

* `Core/Services/VideoDetector.js` 的 MutationObserver 监听了属性变化，回调只处理 addedNodes。旧元素换 src 容易等到 5 秒轮询。seenUrls 用 URL 和 MIME 去重，会吞掉后续同源 play 的更强证据。fetch/XHR 主要看地址特征，MSE 取最近的疑似清单，无法保证与该播放器有关。
* `BrowserViewController.verifyAndNotify` 信任扩展名，连 m4s 也接受，没保留 JS 的 type。`BrowserViewModel` 按 URL 去重，HLS 永远优于 MP4，再按时长排序。短广告 HLS 可压过长片 MP4。只在整页导航时清空，站内换集和旧 HEAD 回调可能混入上一集。
* 引入 MediaObservation，包含文档代号、frame、元素 ID、换源序号、事件、src/currentSrc/source、可见面积、播放位置、时长、静音和最近用户操作。用 WeakMap 分配 ID，原生侧保留 message.frameInfo。监听 src 属性、source 子节点、loadedmetadata、playing、emptied、seeking 与节流 timeupdate。相对地址以 document.baseURI 解析。保留低频补扫，同 URL 更新证据。跨域 iframe 在各自 frame 内观测，不假设主页面可读其 DOM。
* 新建 CandidateResolver。先排除非媒体、分片和未关联的隐藏占位元素。优先用户操作后持续推进的主元素，其次可见主元素已验证的 src，再次同框架同时段的网络线索。短时长或静音只降权。正在播片头广告且正片未准备好时显示“等待正片”并允许手选。清单与子码率按解析关系合并，不删除签名参数。没有高置信候选时显示“在网页点播放后重试”，不要自动投第一个。
* 整页跳转、站内路由变化、同元素换源分别失效相关证据，取消探测并丢弃过期结果。已投电视的会话独立持有资源。用户浏览下一集不打断当前播放，明确点“切换”才接管。

### 2　先验证电视能否直接播放

`CastManager.castVideo` 调用 `VideoProxyServer.proxiedURL`。脚本总附带 pageUrl 和 UA，有任一字段就启代理，导致本可直连的源也依赖手机。代理启动最多同步等待两秒，失败可能返回原地址，缺局域网 IP 时可能返回电视无法用的回环地址。媒体响应经 data(for:) 整体缓冲，条目缺回收。Range 虽已转发，大请求依然可能迟迟没有首字节。

1. 最小实验在调试配置中让选中主元素的原始 HTTPS URL 直接进 AVPlayerItem，保留现有路径作为对照。先测已知可播放的自有 HLS，再测两页。分开记录发现、清单有效、item ready、外部路由、时间推进、电视有声有画六项。仅最后一项需要实机目视确认。若基准片也失败，先排查设备、网络和路由。
2. 改造 VideoProber。仅探测前几项，限制并发、字节、重定向和时间。校验 HTTP 成功与 #EXTM3U、有效变体或分段，按最终响应 URL 解析相对引用。MP4 校验容器和 Range 响应。HEAD 失败不直接淘汰。无 ENDLIST 的滑动清单不要把窗口总长当全片。用 AVPlayerItem 的真实状态做最终本机验证。
3. 直连失败先区分过期、格式、权限、设备和网络。过期让原页重新生成来源并保留续播点。只有在授权允许且对照实验证明需要请求上下文时才启用代理。先异步等 listener ready、验证可达地址、分块转发和取消、会话过期清理。校验网页消息和所有重定向目标，阻止访问本机及内网敏感服务。按域隔离凭据，禁记完整 URL、Cookie 和令牌。不要把登录态交给电视。iOS [后台执行时间有限](https://developer.apple.com/documentation/uikit/extending-your-app-s-background-execution-time)，后台音频配置不能保证任意 HTTP 服务一直运行。
4. 只有 blob 时继续找可独立访问的备选 HLS。若网站原播放器支持 AirPlay，可实验让用户在网页内触发系统选择器，按 frame 和元素 ID 转发 play/pause/currentTime，并监听网页回报。这种模式必须保留页面。纯 MSE blob 不能直接交给电视，详见 [WebKit 说明](https://webkit.org/blog/15036/how-to-use-media-source-extensions-with-airplay/)。对 DRM、禁止外放和不兼容的 DASH 明确报错，不尝试绕过。

### 3　让 App 遥控真实会话

* `LiquidBrowserView` 在没有候选时可能连入口都不显示，且已选 DLNA 时静默走另一条路径。常驻系统 [AirPlay 选择器](https://developer.apple.com/documentation/avfoundation/supporting-airplay-in-your-app)，明确当前目标。取消选择保持本地状态。用可见预览替代 50×50 的 HiddenPlayerView。
* 用一个 @MainActor PlaybackSession 拥有 AVPlayer。将路由状态（本机、外部）和播放状态（准备、缓冲、播放、暂停、结束、失败）分开。现有 play() 后立即 isCasting=true 会让 CastStatusPill 误报。根据 [isExternalPlaybackActive](https://developer.apple.com/documentation/avfoundation/avplayer/isexternalplaybackactive)、item.status、timeControlStatus、时间推进更新 UI。仅在确认外部播放并开始推进后记投屏历史。路由意外断开先暂停，提示恢复或转本机。
* 接管前读取同一元素的时间和播放状态，确认是同一正片才续播。新 item 就绪后暂停原网页元素、定位再播放，失败时提供恢复网页播放。切换会话释放旧观察者、定时器和请求。历史保存页面及集标识、时间，避免持久化短效流地址。
* 保留 NowPlayingBar 的暂停、±15 秒和拖动。由 AVPlayer 周期观察统一驱动控制条、锁屏和系统命令。拖动期间冻结显示，松手仅发一次 seek，按 seekableTimeRanges 限制目标。完成后读回 actual time，忽略旧回调。无有效范围禁用拖动，直播按实际回看窗口处理。

## 按风险拆分交付

| 顺序 | 范围 | 建议验收门槛 |
|---|---|---|
| A · 真机试验 | 原始地址直放、可见预览、外部状态和脱敏时间线 | iPhone 与 Catalyst 分别跑基准片和两页。电视有声画，跳至 10 分钟后继续播放，取消路由不报投屏成功 |
| B · 正片选择 | DOM 事件、候选聚合、异步验证、单卡片 | 固定回归样本覆盖首页占位、延迟赋值、广告加正片、换集、iframe、过期回调。另取 20 个可播放页面，人工核对首选至少 18 个正确，单列无源和受限页 |
| C · 遥控和恢复 | 会话、进度、错误与生命周期 | 连续切集 10 次无双声，拖动后稳定误差目标 ≤2 秒，电视遥控暂停能回显。锁屏 30 分钟、返回前台、电视断开与重连分别记录 |
| D · 仅针对剩余失败 | 对比网页原生外放与按需代理 | 按失败类型统计新增成功数、内存和锁屏稳定性。若直连满足目标则不投入代理重写 |

这些是建议目标，尚未通过真机验收。首个 PR 建议仅做 A，并为 B 固化脱敏 DOM 测试，不同时变更路由、检测和代理三层，以便归因。

## 同期实施的 DLNA 路径

在视频选择面板点电视图标选择 DLNA MediaRenderer，再点视频。关闭 Relay 时电视自行取流，打开后由发送端提供局域网 HTTP 地址。后者仍沿用原代理，不能转码，也无法保证手机挂起后持续工作。切回 AirPlay 前点 Disconnect DLNA。两者共用候选列表和直连策略，各自使用对应播放器的进度。

* 发现使用 IPv4 SSDP，向 MediaRenderer 和 AVTransport 发 M-SEARCH，通过[同一源端口接收应答](https://upnp.org/specs/arch/UPnP-arch-DeviceArchitecture-v1.1.pdf#page=40)。只接受 LOCATION 主机与应答 IPv4 一致的自动发现结果。使用设备描述的 UDN、URLBase、服务版本和 controlURL。未覆盖 IPv6 发现、跨主机控制地址及嵌套设备枚举。
* iOS 自动发现依赖本地网络授权和 [Apple 组播签名权限](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)。当前工程未开启受限的 com.apple.developer.networking.multicast。开发者账号获批后需为 App ID 和签名配置启用并检查真机包。也可直接输入可信电视提供的完整设备描述 XML URL，单独 IP 不能确定端口和路径。
* [AVTransport](https://openconnectivity.org/wp-content/uploads/2015/11/UPnP-av-AVTransport-Service.pdf) 使用 InstanceID 0，先 SetAVTransportURI 再 Play。前台轮询 GetTransportInfo、GetPositionInfo，定期询问 GetCurrentTransportActions。拖动松手发送一次 Seek(REL_TIME)，由下一次回读更新显示。电视可能支持 MP4 但拒绝 HLS 或特定编码，不能从 AirPlay 成功推断 DLNA 成功。
* 真机验收应先用可控的 MP4，再用 HLS。记录发现、目标装载、电视实际音画、电视遥控器暂停后的 App 回显、跳至 10 分钟、停止与断开。还需覆盖不支持 Seek、断网及后台恢复。自动化测试模拟描述与 SOAP 交互，不验证实际组播和解码。
* 本次也将直连设为默认，AirPlay 状态绑定外部播放标记，检测器补上 src 属性监听、可见主元素优先、占位与分片过滤。用相同 WKWebView 方法复测酷播首页无上报，《想你了》页面只上报主元素 HLS。完整换集关联、跨页面续播和代理重写仍是后续工作。

## 2026-12-13 客厅电视实测

Mac Catalyst 实测《想你了》时长 01:47:57。AirPlay 由用户确认音画、暂停、恢复、快进回退和拖动均正常。外放标记曾误报为本地，现补读音频路由，未识别时改用中性文案。实际应用中仍可能上报 1 秒占位 MP4，现已验证它在长片存在时默认折叠。

DLNA 发现曾间歇失败，最终通过原 App 标识发现电视。仅收到 PLAYING 不足以判定播放成功。先停止旧测试会话并加入 DIDL-Lite 元数据后，电视成功拉取 100 秒本地 MP4，随后酷播 HLS 直连成功。用户确认电视有音画并可跳转。协议测试请求 600 秒，首次回读为 594 秒，随后继续推进。

最终在 Web Caster 窗口内选 Living room TV 和酷播正片，底部黑色控制条显示 01:47:57。实际拖动后电视回报 00:15:19，点击暂停后约 00:15:26，恢复后推进至 00:15:32。应用重连现有播放的逻辑通过模拟测试，真机重新接管未确认。未验证 iPhone、锁屏或长时间稳定性。

## iPhone Build 6 验收与自动发现

在 iPhone 上，[本地网络权限和 UDP 组播签名授权](https://developer.apple.com/documentation/technotes/tn3179-understanding-local-network-privacy)分别生效。当前签名没有组播授权。手动连接会在本机保存最后一台电视的设备描述地址、标识和名称。重新打开选择器时通过 HTTP 请求设备描述，校验 UDN 和 AVTransport 后才展示。无 UDN 时使用原地址和名称匹配。含账号、密码、查询参数或片段的地址不保存。IP 或端口变更可能需要重新输入。忘记电视会删除保存记录。

### 申请组播授权的英文草稿

[Apple 申请流程](https://developer.apple.com/help/account/capabilities/capability-requests)要求 Account Holder 提交。用途说明如下。

> WebCast Z lets users select a DLNA TV on their local network to play web video and control playback. While the user has the DLNA TV picker open, the app sends SSDP M-SEARCH requests to 239.255.255.250 on UDP port 1900 for MediaRenderer and AVTransport. It listens for unicast responses and checks the device description for AVTransport before listing a TV. Discovery stops when the picker closes. Many existing DLNA TVs use SSDP and do not advertise their renderer service through Bonjour. Without multicast, users need to enter the device description URL manually.

获批后，在 App ID 和 iOS target 上启用 Multicast Networking，更新分发描述文件，检查导出包签名含 `com.apple.developer.networking.multicast`。在真机上忘记电视，确认同一 Wi-Fi 下首次打开选择器可发现设备，再测关闭选择器后搜索停止。

### 回归检查

* 运行 `node scripts/test-video-detector.js` 检查广告主机、播放事件和不刷新换集。Swift 单测覆盖选源、切集、保存与恢复设备、播放控制。
* 在有局域网地址的 Mac 上运行 `python3 scripts/relay/test.py`。模拟源仅监听回环地址，中转服务会临时监听局域网。检查 HEAD、带 Range 的 HLS、无扩展名的子列表、相对分片、MP4 预检回退和 HTTP 403。
* 真机先投样片，再投同一公开剧集。中转开启时保持前台，验证暂停、跳转、切集。若出现 716，记录提示阶段和 HTTP 状态，避免记录带令牌的视频地址。中转仍不转码。

## Build 7 LG webOS 中转兼容模式

LG UJ6570 真机测试中，电视接受 SetAVTransportURI，随后向中转请求 HEAD 与 GET 播放列表。在请求任何分片之前，Play 返回 501。同一段测试片经连续 MPEG-TS 输出后正常播放。该电视在 TS 模式下声明支持 Seek，实际拒绝 REL_TIME，返回 501。

开启 Relay 并选择 LG 设备时，App 尝试处理带 ENDLIST 的普通 TS 点播列表，支持一层主列表，选择第一个内嵌音频的视频线路。通过至多 6 路并发预检获取分片大小，按实际字节数构造 HTTP Range 响应。启动成本随分片数量和往返延迟增长。播放时按需加载分片，无整片落盘或转码。跳转按目标时间所在分片重新加载并校正 App 时间轴，暂停状态下跳转会在重新播放后发送暂停。

兼容范围限于 1 至 1500 个普通 .ts 分片，单片不超过 64 MiB，大小需可确定且为 188 字节的整数倍。直播、加密、时间线不连续、分离音轨、fMP4、字节范围列表等仍走原 HLS 中转。电视不支持该格式时可改用其他源或 AirPlay。

真机验收使用 Mac 运行与 App 相同的中转与控制代码，72 秒样片测试播放中跳转、暂停、暂停时回退和恢复。iPhone 的实际站点和长视频持续播放需另测。用 `python3 scripts/relay/test.py` 复查跨分片字节请求、越界、分片跳转和资源清除。

## Build 8 完整时间轴与电视端跳转

本节更正 Build 7 中“电视拒绝 REL_TIME”的结论。LG UJ6570 拒绝 Seek（501）的原因是投屏信息未声明资源可跳转。在 `protocolInfo` 与响应头 `contentFeatures.dlna.org` 中声明 `DLNA.ORG_OP=01` 后，电视接受 REL_TIME，显示全片时长，遥控器快进快退有效，App 进度随电视更新。中转的 TS 和支持 Range 的 MP4 均带该声明。按分片重新加载只作为电视仍拒绝跳转时的后备。

实测行为与处理：

* 远距离跳转的首次落点可偏差数十秒至两分钟，从附近再跳一次误差约 2 秒。App 发起的跳转偏差超过 6 秒时自动补跳一次。电视端发起的跳转不补正，App 只跟随。
* 暂停时电视拒绝 Seek，依次发送播放、跳转、暂停。切换状态期间会短暂返回 501、701 或 710，间隔后最多重试 3 次。
* 电视曾有一次报告播放中但进度停住，原因未查明且未能复现。连续 12 次轮询无进展时从当前位置重新加载整片。该恢复仅经单元测试验证。
* iOS 26 起，从滑块旁开始的拖动不会报告结束，由 PlaybackDock 在手指离开且滑块静止后完成跳转。

以上在模拟器运行 App、真实 LG 电视播放 1 小时 15 分剧集时验证，含连续 4 分钟播放。真 iPhone、自动锁屏与 AirPlay 需另测。

## Build 9 重新连接已保存的电视

LG webOS 的设备描述端口会改变，保存的完整地址随之失效。此前列表只在保存的地址有响应时才显示可点的电视，且只请求一次，失败时没有提示。

* 选择窗口始终把上次的电视显示为可点的卡片。点击时优先使用搜索到的同一设备，否则请求保存的地址。端口拒绝连接时，只在该电视的地址上查找新端口（1024 至 2047，从旧端口附近开始，至多 24 路并发，12 秒截止），用 UDN 核对身份，无 UDN 时核对名称。地址无响应时直接报错，不查找。
* 打开窗口期间每 10 秒重新请求一次保存的地址，应对电视刚唤醒的情况。
* 手动连接接受不带端口的 IP。忘记电视前需要确认。
* 以上请求均为单播，不需要组播授权。电视 IP 变更且没有组播授权时，仍需手动输入新 IP。

在模拟器上用旧端口、错误 IP 和仅 IP 三种情况连接真实 LG 电视验证。真 iPhone 需另测。

## Build 10 解锁后续播与拖动修正

iOS 会在 App 进入后台数秒后挂起中转。实测 LG UJ6570 此时先靠缓存继续播放约 2 分钟，随后报告 `PAUSED_PLAYBACK` 并保留位置约 4 分半，再变为 `STOPPED`、位置归零。电视不会自行重新连接。

* 回到前台时，中转在原端口重新监听，已有连接不受影响。原端口被占用时改用其他端口，重新投送时更新地址。监听限定为 IPv4：iOS 模拟器上，双栈监听在 IPv4 端口被占用时仍报告就绪。
* 离开前在播放、电视已暂停且不再读取中转时，从停下的位置自动重新加载。离开超过 30 分钟不自动开播。
* 电视已卸载视频时，App 保留该集和最后位置，由用户点播放继续。
* iOS 26 上，连接断开后未完成的写入不会结束，中转会误以为电视仍在读取。连接失败时主动取消。
* iOS 27 的 Slider 在每次移动时都报告结束，因此不再使用该回调，拖动统一在手指离开且滑块静止 300 毫秒后完成。
* 查找端口改为至多 96 路并发，单次 1 秒超时，截止时间仍为 12 秒。
* 中转开关会保存。没有 Wi-Fi 时，本机播放直接使用原地址。

在 iOS 27.3 模拟器上投送到真实 LG 电视验证。锁屏后用暂停进程模拟系统挂起。真 iPhone 锁屏与 AirPlay 需另测。

## Build 11 后台继续传输

中转投屏时，App 用 iOS 26 的 `BGContinuedProcessingTask` 请求在离开前台后继续运行，系统以实时活动显示进度，用户可在其中取消。不经过中转的投屏不请求。

* 点投屏时立即提交请求，策略为 `.fail`：不能马上运行就放弃。被拒绝或结束后，用户点播放、跳转，或回到 App 且需要续播时再次提交。
* 任务标识为 `<Bundle ID>.cast.<UUID>`，每次投屏注册一个新标识，同一标识注册两次会使 App 崩溃。Info.plist 只需 `BGTaskSchedulerPermittedIdentifiers`，不需要新的后台模式。
* 系统会结束没有进展的任务，因此进度每次轮询都上报，向后跳转也不减少。暂停时没有进展，任务可能被系统结束。
* 任务运行期间，电视的暂停和停止按平时处理，回到 App 不重启中转监听。
* 任务被系统或用户结束后，按 Build 10 的续播流程处理，离开时间从任务结束时算起。系统不区分这两种结束原因。
* 任务仍有效但超过 15 秒没有轮询电视时，视为 App 曾被挂起，同样进入续播流程。
* 电视连续 20 次没有回应时结束任务，避免耗电。

模拟器和 Mac Catalyst 不支持该接口，模拟器会返回 `unavailable`，此时行为与 Build 10 相同。控制逻辑由单元测试覆盖，实际后台运行时长只能在真机上验证。

## Build 12 自动发现电视

iPhone 上发往 239.255.255.250 的组播搜索需要 Apple 单独批准的授权，当前签名没有，因此首次使用必须手动输入 IP。[单播 UDP 不需要这项授权](https://developer.apple.com/forums/thread/663875)，只需要本地网络权限。

* 打开选择窗口后，除原有组播外，再向本机所在网段的每个地址单独发 M-SEARCH，每个网段至多 254 个。没找到电视时每 5 秒重发一次，找到后每 10 秒一次，关闭窗口即停止。
* 实测 LG UJ6570 只有一个与 DLNA 无关的服务（9080 端口）回应单播。它只回应 `ssdp:all` 和 `upnp:rootdevice`，并要求 HOST 写组播地址；写电视自己的地址时没有回应。
* 回应的地址不是播放服务时，在同一设备的 1024 至 2047 端口查找 AVTransport。一次只查一台，每次搜索每台至多一次。描述中写明是其他设备的（灯、路由器、打印机）不查，DIAL 设备和 LG 设备除外。
* 保存的电视换了 IP 后，点击原来的卡片会等待搜索结果，按 UDN 核对后连接并保存新地址。这更正 Build 9 一节中“仍需手动输入新 IP”的说法。
* 只有所有地址都发不出去时才提示无法搜索，因为没有授权时组播总是失败。
* 手动连接时暂停搜索，避免超过 iOS 每个 App 256 个打开文件的限制。

在真实网络中去掉组播后连续搜索 5 次，都在约 5.5 秒内找到电视，没有误报。模拟器中让组播发送失败，验证了首次使用和保存的 IP 过期两种情况。真 iPhone 未测。不回应单播的电视仍需手动连接，申请组播授权可以覆盖这类电视。

## Build 13 连续快进与后退

LG UJ6570 处理一次 Seek 约需 0.85 秒，随后载入 1 至 3 秒，载入中以 710 拒绝新的 Seek。此前每按一次 15 秒键就发一次 Seek，等待答复期间的按键被丢弃，载入期间的按键每次被拒后等 1 秒重试。用按此行为模拟的电视测试，连按 4 次只前进 15 秒。

* 按键立即改变显示的位置并累加，停止按键 0.4 秒后只发一次 Seek，目标为最终位置。拖动进度条仍立即发送。
* 电视正在答复或载入时先记住最新目标，等它报告播放或暂停后再发，最多等 15 秒。
* 跳转后电视可能短暂报告旧位置或偏离的位置。此后 4 次计数内只接受与目标相差 6 秒以内的报告，显示的时间不会往回跳。电视确实停在别处时，随后按实际位置显示。
* 跳转前后每 0.25 秒询问一次电视，以便尽早发现载入完成。超时和卡住等计数仍按秒累计，不受影响。
* 停止播放、更换视频或重新载入时，未发出的跳转作废。

电视自身的载入时间无法缩短。本节只涉及 DLNA，AirPlay 与本机播放的按键未改动。

## Build 14 端口探测

Build 12 依赖电视回应逐个地址的直接提问。隔天复测，同一台 LG UJ6570 对直接提问的回应为 0/10，对组播提问为 10/10；此前代为应答的是与投屏无关的服务，它是否应答不受我们控制。iPhone 没有组播权限，因此搜索不到电视。

* 在原有提问之外，同时尝试同一网段每个地址上电视常开的 TCP 端口，只建立连接并立即关闭，不发送数据。
* LG webOS 为 3001、3000。端口开着，再在 1024 至 2047 中查找投屏服务，它的端口在电视重启后会变。
* 三星 9197、索尼 52323、松下 55000、飞利浦 49152 至 49154 直接读取已知位置的设备描述，不是播放器就不再尝试其他端口。这些来自公开资料，没有实机验证。
* 没有任何反应的地址排到最后再试。同时最多 64 个连接；逐端口查找播放器时暂停探测，避免超过 iOS 的文件数上限。
* 没有找到电视时持续重试，以便电视刚开机或刚允许本地网络权限后也能找到。

Mac 上不使用组播，对真实电视搜索 10 次均找到，用时 0.3 至 2.9 秒；同一时刻 Build 13 的方法 9 秒内没有找到。尚未在 iPhone 上验证。

同时修正连按 15 秒键时等待电视载入的时限：改为按询问次数计算，并且不计入命令答复的时间，避免设备繁忙时过早发送而被电视拒绝。

已向 Apple 申请组播权限（com.apple.developer.networking.multicast）。获批后需要在 App ID、描述文件和 entitlements 中启用；代码已经会先发送组播提问，无需改动。
