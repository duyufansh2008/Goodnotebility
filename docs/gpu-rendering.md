# Miles Write GPU 渲染

## 源码审计

| 路径 | 已有机制 | 本次变更 |
| --- | --- | --- |
| 输入与文档 | Pointer Events、原生触控补接、合并采样、预测与压感。Scene、历史与 IndexedDB 保存真实笔迹。 | Worker 与主线程 WebGPU 共用原有即时铅笔预览。压力下合并显示请求，真实采样仍进入同一条笔迹。 |
| 已提交场景 | 空间网格、量化分辨率的 512 像素图块、局部失效，以及导航的预挂载图块和合成器变换。PDF 按需光栅化可见页和邻页。 | 导航压力决定下一片覆盖区域的图块精度。停下后等待当前视角的高清画板就绪再切换。 |
| 画板 WebGPU | Worker 持有转移后的 OffscreenCanvas。已提交图块可绘到保留的 Canvas 2D 表面。荧光笔、橡皮和整形使用 WebGPU 合成。 | 底图按损伤局部分配并清除旧附件内容。底图、遮罩和输出 pass 使用同一个编码器。按 LRU 周转图块纹理和绑定组。实例缓冲区按容量复用。 |
| Liquid Glass | 官方共享 WebGL2 引擎处理周围反射、控件形变及弹窗。纸面有独立的导航图集。滑杆有独立着色器。 | 纸面工具栏和编辑控件可以用 WebGPU 绘制，保留同一组光学方程。导航图集只光栅化即将上传的矩形。已覆盖区域移动时只更新采样坐标。 |
| 设备与降级 | 各 JS realm 内共享 Device lease。Worker 与 Window 通过 OffscreenCanvas 及 ImageBitmap 交接。 | 设备失效时清除共享 lease，从最新 Scene 重建画板 GPU 后端。重建期间可以继续用 Canvas 2D 编辑。玻璃保留 WebGL2 与 CSS 路径。 |

## 调度与资源

FramePacing 只在绘制请求到来时短时观察连续的浏览器动画回调，以窗口低分位数估计周期。屏幕刷新由浏览器控制。CPU 绘制时间、Worker 往返时间、GPU 队列深度及可用的 GPU 时戳共同反馈给导航。降低精度需要持续压力和切换冷却，交互中的恢复需要更长的稳定窗口。光学背景缩放限制在 0.875–1.0，镜片最终输出保持原有精度。主线程及时提交铅笔最新像素，荧光笔和橡皮在容量释放后合并绘制新样本。

纸面 Worker 同时处理一个未确认的场景消息，GPU 路径保留最多两个未完成的提交。绘制回执用于前景交接，onSubmittedWorkDone 用作释放容量的异步信号。玻璃 Worker 在快照和 GPU 完成之间最多保留三个镜片任务，同一镜片的额外请求合并到最新脏状态。弹窗的成对镜片、周围 DOM 反射及光学过渡继续由官方引擎绘制。静止画板按事件唤醒。

纸面图块缓存最多保留 24 个 RGBA 纹理槽位，约 24 MiB。大损伤区域在编码当前帧时可暂时引用更多槽位，并于提交后缩回预算。每次复用前完整上传新图块。笔画累积遮罩保持全画布精度，局部底图按 128 像素对齐分配。局部输出通过浏览器 Canvas 互操作交给保留表面，零复制取决于实现。玻璃从 Canvas 暂存区或 ImageBitmap 上传，应用无需读回像素并再次上传。没有跨 GPU Device 的共享假设。

## 诊断指标

给工作区页面加上 `?render-metrics`，即可在页面本地订阅以下事件。默认不分发详细指标，也不上报远端。

- `write-render-metrics` 提供浏览器动画回调间距的 P50/P95/P99、由估计周期推导的错过回调占比及各层 CPU 执行时间分位数和更新频率。
- `write-paper-worker` 提供 Worker 绘制 CPU 时间和主线程到 Worker 回执的往返时间。
- `write-gpu-metrics` 提供 CPU 编码结束及提交时间、队列完成等待时间、待完成深度、估计纹理分配及上传字节，画板还提供图块缓存命中和未命中。支持时通过 timestamp-query 记录首个到最后一个渲染 pass 之间的 GPU 执行时间。没有查询结果时省略 gpuMs。

浏览器回调、CPU 提交、GPU 计时、画布可读取的新像素和实体屏幕首次发光属于不同时间点。测试中的画布读回只用于实验测量。

## 性能对照和边界

Linux x86-64，Playwright Chromium 153.0.8010.12，SwiftShader 软件 GPU，900×660，DPR 1，开启减少动态效果。使用同一份 300 笔画板及一个平移探针，先平移 64 次，再连续书写 64 次和运行单独的荧光笔负载。下表记录 `dedf37d` 与首轮启用局部底图、背压和玻璃图集的构建交错运行三轮的中位数。后续整合了 `18f2298` 的套索功能，并用该线上发行包复核当前像素。

| 指标 | 基线 | 优化 |
| --- | ---: | ---: |
| 平移输入与主线程 RAF 回调累计 CPU 墙钟时间 | 275.8 ms | 93.3 ms |
| 平移 Canvas 复制次数，去掉测试探针自身 | 496 | 12 |
| 平移画布像素出现 P50 / P95 / P99 | 92.1 / 166.0 / 202.9 ms | 29.8 / 56.3 / 1856.5 ms |
| 铅笔画布像素出现 P50 / P95 / P99 | 16.9 / 25.6 / 98.1 ms | 16.5 / 37.0 / 119.5 ms |
| 铅笔 Canvas 复制次数，去掉测试探针自身 | 31 | 17 |
| 荧光笔最大单张 RGBA 附件 | 5.10 MiB | 1.00 MiB |
| 荧光笔累计附件分配 | 9.65 MiB | 4.92 MiB |
| 荧光笔纹理上传估计 | 2.00 MiB | 2.00 MiB |

每轮 64 个更新时 P99 等于最慢一次更新。平移探针在软件 GPU 首几次同步 Canvas 读回出现 1.6–2.0 秒尾部延迟。一次独立复查中 64 次更新的探针读回累计耗时 5.83 秒。保留了这项回退，且用 fast-pan 的无读回阶段独立检查浏览器帧节奏。铅笔的 P95 和 P99 在该探针实验中也上升。

最终构建与已发布的 `18f2298` 重新做了一组配对。平移像素 P50/P95/P99 为 80.0/110.1/126.3 → 26.4/58.6/1883.1 ms，铅笔为 16.7/27.7/119.6 → 16.5/26.3/97.4 ms。平移 Canvas 复制次数为 496 → 18，铅笔为 31 → 17，单张附件和累计附件分配与上表一致。平移的尾部读回尖峰在最终构建中仍能复现。

在相同的 192 帧往返平移脚本中，无读回阶段的 Chromium 帧间隔中位数由 250 降至 33 ms，P95 由 433 降至 150 ms，P99 由 517 升至 767 ms。WebKit 中位数由 95 降至 51 ms，P95 由 143 降至 88 ms，P99 由 189 降至 104 ms。两边优化后的 20 次跨边界帧均通过笔迹与工具栏折射检查，也通过实际合成截图的双指缩放和停止后的高清交接检查。

## 回归验证

- 类型检查无错误或警告，前端与服务端均可构建。调度单测覆盖合成 144 Hz 周期和分辨率滞后。
- Chromium 对照同一上游发行包的 WebGPU，以及 Canvas 2D/WebGL2 参考。铅笔、荧光笔、橡皮、撤销和玻璃像素均在原有阈值内。WebKit 的 Canvas 2D/WebGL2 与基线对照一致。
- Chromium 实测 Worker 及主线程 WebGPU 设备销毁后的 Canvas 2D 降级和 GPU 重建。模拟 GPU 完成延迟时，队列峰值为两帧，122 个触笔样本完整持久化。12 次画板尺寸切换共创建 26 张累积遮罩，释放其中 24 张，只保留两张当前尺寸的遮罩。
- Chromium/WebKit 核心浏览器回归通过离线重开和编辑、导入导出、撤销重做、触笔、触控导航和快速连续落笔；套索的移动、缩放、分组和恢复也通过两个引擎。
- 两个浏览器均通过 120 页 PDF 的按需光栅化、跳页和离线文档回归，以及 AI 助教批注、PDF 采样、公式、文本和工作簿写入测试。
- Chromium 移动视口和 WebKit 重复打开画板菜单，触发器与弹窗的四个边缘通过像素检查。Chromium 用延迟快照的夹具覆盖运行中和启动时两种情形。
- Chromium 和 WebKit 的 Drive 回归覆盖授权接受与拒绝、跨设备恢复、断网补传、重命名、删除和账户隔离。

局部输出仍通过浏览器的 Canvas 合成，荧光笔和橡皮的两张累积遮罩仍覆盖整个背板。大屏幕的全精度受现有最大画布尺寸与面积预算限制。纹理统计为应用层逻辑字节，浏览器内部所有分配、长时间堆内存及真实 Apple 设备的功耗、物理屏幕刷新率和端到端 Apple Pencil 延迟仍待验证。下一轮应以真实 iPad Pro 的长时书写与快速平移、Safari 帧轨迹和高速摄影测量为依据，再判断是否值得将累积遮罩拆为图块。

## Liquid Glass 后端迁移

对照点为调度与图块优化之后的 `e5bb629`。此次迁移沿用纸面 Worker、Canvas 2D 即时墨迹、图块精度控制、受损区域更新以及已经测过的画板提交背压。

| 路径 | 支持 WebGPU 的硬件 | 兼容路径与诊断 |
| --- | --- | --- |
| 持久化画板 | Worker WebGPU，必要时使用窗口 WebGPU | Canvas 2D。查看 `.paper[data-renderer]` |
| 即时墨迹和铅笔尖端 | Canvas 2D，保留设备可用精度与输入采样 | `.paper` 与 `.pencil-tip` |
| 固定工具栏和编辑控件的纸面折射 | 每组一个 WebGPU 图集与合成表面，共用窗口 Device | WebGL2 或独立玻璃表面。查看 `.live-lenses[data-renderer]`、`data-renderer-reason` |
| 弹窗和玻璃表面 | 窗口 WebGPU。反射混合在 GPU 纹理上完成 | WebGL2，完全不可用时 CSS。查看玻璃 canvas 的 `data-renderer` 和根元素的 `data-glass-renderer` |
| 滑杆、开关 | 窗口 WebGPU，与玻璃表面共用 Device | WebGL2 或 CSS。查看控件 canvas 的 `data-renderer` 或根元素的 `data-slider-renderer` |
| 入场聚拢、波纹与模糊 | 窗口 WebGPU。波纹中间图与 mipmap 留在同一 Device，准备和屏幕输出合并提交 | WebGL2、简化 WebGL 波带或浏览器过渡。查看 `[data-glass-gather]`、`[data-sweep-band]` 的 `data-renderer` 和 `data-renderer-reason` |

窗口内共享 Device、队列与 mipmap 管线。画板 Worker 保留自己的 Device 与位图交接。DOM、纸面导航图块与 PDF 依旧通过局部 Canvas 快照上传。浏览器负责上传与合成，Web 标准没有提供这里可以依赖的跨 Device/Worker 零复制保证。玻璃普通表面仍使用浏览器的 Canvas 合成，迁移移除了玻璃专用 Worker 的往返位图传输。工具栏光学模型继续使用同一着色器，按 Atlas 可见范围裁剪，并复用纹理、缓冲区和绑定组。首个可见帧由浏览器合成截图验证。

Chromium 确认是 SwiftShader 软件适配器时，工具栏图集和大面积多级模糊波纹选择 WebGL2。采集与普通表面仍可使用 WebGPU。这个例外要求浏览器同时报告软件降级标记与 `swiftshader` 架构，未依据操作系统、浏览器或设备型号猜测。

详细遥测使用 `?render-metrics`。浏览器 RAF 间距、CPU 提交、支持时的 GPU 时戳、异步队列完成耗时各自独立。像素读回探针包含浏览器调度与读回开销。实际屏幕刷新率、Apple Pencil 端到端可见延迟、原生 Metal 并排测试及设备功耗需要在真实 Apple 设备上复验。后续需要对大范围波纹与模糊、普通玻璃表面的浏览器合成上传以及极端负载的 P99 做硬件采样。

### 迁移前后测量

同一台 Linux x86-64 主机、Playwright Chromium 153.0.8010.12、SwiftShader、相同 DPR、视口和测试画板。快速平移的 192 次 RAF 间隔在取像素前采集，另用 20 次跨图块交互检查笔迹、工具栏折射与停止后交接。各轮的 P99 和读回探针存在较大波动。

| 观测 | e5bb629 | 迁移构建，自动选择 | 测试覆盖，强制 WebGPU 图集 |
| --- | ---: | ---: | ---: |
| 串行复测快速平移 RAF P50 / P95 / P99 | 33 / 200 / 717 ms | 33 / 167 / 200 ms | 50 / 250 / 333 ms |
| 串行复测跨图块像素探针 P95 | 81 ms | 135 ms | 263 ms |
| 首帧与后续复测 | 首帧通过 | 首帧通过 | 首帧与后续折射通过 |
| 300 笔画板静止后的新 GPU 提交 | Worker 0，Window 0 | Worker 0，Window 0 | — |

第一组测试的 RAF P95 为 150 / 150 / 200 ms，像素探针 P95 为 126 / 118 / 228 ms。自动选择的读回探针在两组测试中有升有降。软件 GPU 上完整入场的首帧、中位帧间隔和尾帧因浏览器争用和画面快照开销波动，未观察到可重复的 WebGPU 波纹净收益。上表支持保留软件适配器例外，不能外推到 Apple Silicon。次级探针的读回和 RAF 计数衡量的是浏览器表现。

WebGPU 和 WebGL2 波纹在 0.12、0.34、0.52、0.74 四个动画阶段的像素平均通道差异分别为 0.384、0.225、0.023、0.014（8 bit）。这些阶段超过 12 的像素通道占比均低于测试输出精度 0.0001。Chromium 窗口控件像素对照通过，WebKit 回归使用兼容后端。受控 GPU 压力下峰值为两个未完成画板提交，122 个合成非预测触笔样本完整保留。12 次尺寸变化创建 26 张遮罩，释放 24 张，保留两张当前遮罩。运行时间足以覆盖重复调整和重建，真实设备长时内存与耗电仍待实测。Chromium 和 WebKit 均通过 120 页 PDF 按需光栅化、导出及离线重开、AI 助教和模拟 Drive 同步回归。窗口 Device 数量在 Worker 纸面和窗口纸面两种模式下均为一个。

使用基线发行目录的绝对路径复现对照。各浏览器性能用例串行运行。

```sh
WRITE_BASE_DIST=/path/to/e5bb629/dist WRITE_ENGINES=chromium node tests/fast-pan.mjs
WRITE_ENGINES=chromium node tests/fast-pan.mjs
WRITE_ENGINES=chromium WRITE_GLASS_BACKEND=webgpu node tests/fast-pan.mjs
WRITE_BASE_DIST=/path/to/e5bb629/dist node tests/renderers.mjs
WRITE_BROWSER=webkit WRITE_BASE_DIST=/path/to/e5bb629/dist node tests/renderers.mjs
node tests/glass-transition-pixels.mjs
WRITE_GLASS_BACKEND=webgpu node tests/glass-transitions.mjs
WRITE_GLASS_FALLBACK=1 node tests/glass-transitions.mjs
```
