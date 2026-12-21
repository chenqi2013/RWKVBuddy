// MCP Streamable HTTP. A session belongs to one run, never to the model.
const versions = ['2025-11-25', '2025-06-18', '2025-03-26'];
const maxBytes = 1024 * 1024;

async function readReply(response, id) {
  const stream = response.headers.get('content-type')?.startsWith('text/event-stream');
  const decoder = new TextDecoder();
  let buffer = '', bytes = 0;
  if (!response.body) throw new Error('MCP 响应为空');
  for await (const chunk of response.body) {
    bytes += chunk.length;
    if (bytes > maxBytes) throw new Error('MCP 响应超过 1 MB');
    buffer += decoder.decode(chunk, {stream:true});
    if (!stream) continue;
    const blocks = buffer.split(/\r?\n\r?\n/);
    buffer = blocks.pop();
    for (const block of blocks) {
      const data = block.split(/\r?\n/).filter(line => line.startsWith('data:'))
        .map(line => line.slice(5).trimStart()).join('\n');
      if (!data) continue;
      const message = JSON.parse(data);
      if (message.id === id && !message.method) return message;
    }
  }
  if (stream) throw new Error('MCP 事件流未返回本次请求的结果');
  return JSON.parse(buffer + decoder.decode());
}

export class McpClient {
  constructor({url, token}, signal) {
    const endpoint = new URL(url);
    if (endpoint.username || endpoint.password || endpoint.hash || endpoint.search ||
        !(endpoint.protocol === 'https:' || endpoint.protocol === 'http:' &&
          ['localhost','127.0.0.1','[::1]'].includes(endpoint.hostname))) {
      throw new Error('MCP 请使用 HTTPS 或本机 HTTP 地址，不要在地址中放入凭据或查询参数');
    }
    this.url = endpoint.href;
    this.token = token;
    this.signal = signal;
    this.sequence = 0;
    this.tools = new Map();
  }
  headers() {
    return {
      'content-type':'application/json', accept:'application/json, text/event-stream',
      ...(this.token ? {authorization:'Bearer ' + this.token} : {}),
      ...(this.version ? {'mcp-protocol-version':this.version} : {}),
      ...(this.session ? {'mcp-session-id':this.session} : {}),
    };
  }
  async rpc(method, params, notify = false) {
    const id = notify ? undefined : ++this.sequence;
    const signal = AbortSignal.any([this.signal, AbortSignal.timeout(method === 'tools/call' ? 60000 : 10000)]);
    const response = await fetch(this.url, {method:'POST', signal, redirect:'error', headers:this.headers(),
      body:JSON.stringify({jsonrpc:'2.0', id, method, params})});
    if (method === 'initialize') this.session = response.headers.get('mcp-session-id');
    if (!response.ok || notify) {
      await response.body?.cancel();
      if (!response.ok) throw new Error('MCP ' + method + ' HTTP ' + response.status);
      return;
    }
    let reply;
    try { reply = await readReply(response, id); }
    catch (error) {
      if (error instanceof SyntaxError) throw new Error('MCP 服务返回的 JSON 无效');
      throw error;
    }
    if (reply?.jsonrpc !== '2.0' || reply.id !== id || !reply.result || reply.error)
      throw new Error('MCP ' + method + ' 失败，请检查服务和工具参数');
    return reply.result;
  }
  async discover() {
    const hello = await this.rpc('initialize', {protocolVersion:versions[0], capabilities:{},
      clientInfo:{name:'RWKVBuddy',version:'1.0.0'}});
    if (!versions.includes(hello.protocolVersion) || !hello.capabilities?.tools)
      throw new Error('服务未提供兼容的 MCP 工具能力');
    this.version = hello.protocolVersion;
    await this.rpc('notifications/initialized', {}, true);
    let cursor;
    for (let page = 0; page < 4; page++) {
      const list = await this.rpc('tools/list', cursor ? {cursor} : {});
      if (!Array.isArray(list.tools)) throw new Error('MCP 工具清单格式无效');
      for (const tool of list.tools) {
        if (!/^[\w.-]{1,128}$/.test(tool?.name) || typeof tool.name !== 'string' ||
            tool.inputSchema?.type !== 'object') continue;
        const entry = {name:'mcp.' + tool.name, description:String(tool.description || '').slice(0,300),
          inputSchema:tool.inputSchema};
        if (JSON.stringify(entry).length > 8000) continue;
        this.tools.set(entry.name, entry);
        if (this.tools.size === 64) break;
      }
      cursor = list.nextCursor;
      if (!cursor || this.tools.size === 64) break;
    }
    if (!this.tools.size) throw new Error('没有发现可用的 MCP 工具');
    return [...this.tools.values()];
  }
  async call(name, args) {
    if (!this.tools.has(name)) throw new Error('未注册的 MCP 工具');
    const result = await this.rpc('tools/call', {name:name.slice(4), arguments:args});
    if (result.isError) throw new Error('MCP 工具报告失败，请检查外部系统状态');
    const text = result.structuredContent != null ? JSON.stringify(result.structuredContent) :
      result.content?.filter(part => part.type === 'text').map(part => part.text).join('\n');
    if (text == null) throw new Error('MCP 工具没有返回有效结果');
    return {text:text.slice(0,5000), truncated:text.length > 5000};
  }
  async close() {
    if (!this.session || this.signal.aborted) return;
    try {
      const response = await fetch(this.url, {method:'DELETE', headers:this.headers(),
        signal:AbortSignal.any([this.signal,AbortSignal.timeout(2000)]),redirect:'error'});
      await response.body?.cancel();
    } catch { /* Session expiry is also handled by the server. */ }
    this.session = null;
  }
}
