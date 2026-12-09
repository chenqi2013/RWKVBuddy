AMD395 RWKV 网页采样兼容补丁

用途：让当前 native/demos/rwkv7-batch-amd395 后端支持桌面端的单候选网页请求。
不包含模型权重，不更改 qualified HIP 模型内核、原有聊天批宽或已有模型注册。

更新：.47 同事部署的新版原生服务已经提供 /v1/completions 和独立的 Gradio 惩罚模式，无需再安装旧补丁。安装器检测到该接口时会保留新版本、不做覆盖。以下安装步骤仅适用于原来的旧版 demo。
新版网页调用 prompt 原始续写，响应为 choices[].text；可以继续使用原 alpha_* 参数。Gradio 则使用 presence_penalty/count_penalty/penalty_decay，不能与 alpha_* 混传。

在后端所在机器运行：
  <RWKV Python> install.py <native/demos/rwkv7-batch-amd395 的绝对路径>
例如：
  C:\Users\AMD\RWKV395\venv\Scripts\python.exe install.py C:\Users\AMD\RWKV395\native\demos\rwkv7-batch-amd395

安装器只接受已验证版本的精确代码锚点；文件变化时会在写入前停止。修改前复制 engine.py、server.py 到该目录下带时间戳的 vibe-backup-*，然后安装 vibe_sampling.py。更新后需重启该 RWKV 服务。
本机此次已安装；/api/config 的 vibe_html.version=1 表示正在运行补丁版本。
回退：停止服务，将对应备份目录里的 engine.py、server.py 复制回原位置后重启。不要删除模型和 runtime-windows。

兼容范围：
- /v1/chat/completions 接受 contents:[完整原始prompt]，不再追加另一轮 Assistant。
- 本桌面端默认一个网页，因此 contents 当前仅接受1项。多路独立HTTP请求仍可进入原聊天合批队列；并非实现原示例的24项单请求接口。
- top_k=60、temperature=1、top_p=.5、max_tokens=20000 都进入采样路径。
- alpha_* 使用 Lightning V1 HIP 采样器的惩罚递推：
  对每个token保存 p，采样前从logits减去p；采样后全部p乘以alpha_decay；被选token原p为0则加alpha_presence，否则加alpha_frequency。
  每路维护独立惩罚，混合配置也不会共享；torch运算实现同一递推，不宣称与Lightning原生内核逐位相同。
- pad_zero=true 给token序列补一个前导token 0。
- chunk_size=128 控制流式输出分块，不更改已经优化的prefill块尺寸。原路径的首次token包可能提前送达。
- enable_think=false 表示contents已自行带好assistant续写前缀；不二次添加思考标签。true会被显式拒绝。
- 未传这些选项的请求保留原来top_k=500、无重复惩罚、不补0和按时间刷新的默认行为。

参考：
https://github.com/RWKV-Vibe/rwkv-vibe-code/blob/189b74463dfbf98d793be8d92dd82ec51996d927/src/lib/model-settings.ts
https://github.com/RWKV-Vibe/rwkv_lightning/blob/main/infer/rwkv_batch/hip/sampling.hip

验证：
  <RWKV Python> test_compat.py
设置 RWKV_COMPAT_TEST_TARGET 为已安装补丁的demo目录后再运行，会额外测试真实Engine的单路、混合合批、参数解析与补0路径，使用CPU假权重，不重新载入模型。
