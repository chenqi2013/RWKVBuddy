import {randomUUID} from 'node:crypto';
import {spawn} from 'node:child_process';
import {lstat, realpath, readdir, readFile, writeFile, rename, unlink} from 'node:fs/promises';
import {isAbsolute, join, dirname, parse, resolve} from 'node:path';
import {startStatistics} from './statistics-mcp.mjs';
import {McpClient} from './mcp-client.mjs';

const local = [
  {name:'local.search', description:'按关键词检索授权知识库，返回文件、行号和原文', arguments:{query:'关键词'}},
  {name:'local.read', description:'读取授权目录内的 UTF-8 文本', arguments:{path:'相对路径',offset:0}},
  {name:'local.write', description:'新建或覆盖授权目录文本，需用户确认', arguments:{path:'相对路径',content:'完整内容'}},
  {name:'local.delete', description:'将文件改名移入同目录暂存，需用户确认', arguments:{path:'相对路径'}},
  ...(process.platform === 'win32' ? [{name:'desktop.open',description:'用 Windows 记事本打开授权文本，需用户确认',arguments:{path:'相对路径'}}] : []),
];
const supported = /\.(txt|md|csv|tsv)$/i;
const safePart = part => part && !/^[.\s]|[. ]$|[\\/:*?"<>|\x00-\x1f\u202a-\u202e\u2066-\u2069]|^(con|prn|aux|nul|com\d|lpt\d)(?:\.|$)/i.test(part);
const revision = stat => [stat.dev,stat.ino,stat.mtimeMs,stat.ctimeMs,stat.size].join(':');

async function fileInfo(root, path, allowNew = false) {
  const parts = typeof path === 'string' ? path.split(/[\\/]/) : [];
  if (!parts.length || parts.length > 8 || !parts.every(safePart) || !supported.test(path))
    throw new Error('仅允许授权目录下的 TXT、MD、CSV、TSV 相对路径');
  if (await realpath(root) !== root) throw new Error('授权目录已改变');
  let target = root;
  for (const [i, part] of parts.entries()) {
    target = join(target, part);
    const last = i === parts.length - 1;
    const stat = await lstat(target).catch(error => {
      if (error.code !== 'ENOENT') throw error;
      return null;
    });
    if (!stat && last && allowNew) return {target, version:null};
    if (!stat || stat.isSymbolicLink() || (last ? !stat.isFile() || stat.nlink !== 1 : !stat.isDirectory()) ||
        await realpath(target) !== target) throw new Error('文件不存在、路径大小写不匹配或包含链接');
    if (last) {
      if (stat.size > 1024*1024) throw new Error('授权文本单个文件上限为 1 MB');
      return {target,version:revision(stat)};
    }
  }
}

async function search(root, query, signal) {
  if (typeof query !== 'string' || !query.trim() || query.length > 200) throw new Error('请输入 1–200 字检索词');
  const hits = [], queue = [''];
  let scanned = 0, visited = 0, skipped = 0;
  while (queue.length) {
    const dir = queue.shift();
    const full = join(root,dir);
    if (await realpath(full) !== full) throw new Error('检索目录已改变');
    for (const item of await readdir(full, {withFileTypes:true})) {
      signal.throwIfAborted();
      if (++visited > 2000 || scanned >= 100 || hits.length >= 12) return {hits,scanned,skipped,limited:true};
      if (!safePart(item.name) || item.isSymbolicLink()) continue;
      const path = dir ? dir + '/' + item.name : item.name;
      if (item.isDirectory() && path.split('/').length < 8) queue.push(path);
      if (!item.isFile() || !supported.test(path)) continue;
      try {
        const {target} = await fileInfo(root,path);
        const lines = (await readFile(target,'utf8')).split(/\r?\n/);
        scanned++;
        for (const [i,line] of lines.entries()) {
          const at = line.toLowerCase().indexOf(query.toLowerCase());
          if (at < 0) continue;
          hits.push({path,line:i+1,text:line.slice(Math.max(0,at-80),at+200)});
          if (hits.length >= 12) return {hits,scanned,skipped,limited:true};
        }
      } catch { skipped++; }
    }
  }
  return {hits,scanned,skipped,limited:false};
}

function openEditor(path) {
  return new Promise((resolve,reject) => {
    const child = spawn(join(process.env.SystemRoot,'System32','notepad.exe'),[path],
      {shell:false,stdio:'ignore',windowsHide:false});
    child.once('error',reject);
    child.once('spawn',()=>{child.unref();resolve({opened:true});});
  });
}

export class ExternalTools {
  constructor(config, signal, send) {
    this.signal = signal;
    this.send = send;
    this.folder = config.folder;
    this.statistics=config.builtin==='statistics';
    if(this.statistics && config.url) throw Error('每次只允许一个 MCP 服务');
    this.mcp = config.url ? new McpClient(config,signal) : null;
    this.denied = false;
  }
  async discover() {
    const tools = [];
    if (this.folder) {
      if (!isAbsolute(this.folder) || resolve(this.folder) === parse(this.folder).root ||
          (await lstat(this.folder)).isSymbolicLink()) throw new Error('请选择非根目录、非链接的知识库文件夹');
      this.root = await realpath(this.folder);
      if (!(await lstat(this.root)).isDirectory()) throw new Error('授权目录不可用');
      tools.push(...local);
    }
    if(this.statistics && !this.mcp){
      this.endpoint=await startStatistics(this.signal);
      this.mcp=new McpClient(this.endpoint,this.signal);
    }
    if (this.mcp) {
      const entries = await this.mcp.discover();
      // Keep large schema collections out of every model turn.
      if (Buffer.byteLength(JSON.stringify(entries)) > 12000) {
        tools.push({name:'tools.describe',description:'按完整名称查询 MCP 工具所需参数，调用前请先查看',arguments:{name:'mcp.工具名'}});
        tools.push(...entries.map(({name,description})=>({name,description:description.slice(0,40)})));
      } else tools.push(...entries);
    }
    if (!tools.length) throw new Error('请先选择授权目录或配置 MCP 地址');
    this.catalog = tools;
    return tools;
  }
  // Only one final speaker can request an action. No grant survives a call.
  async confirm(details) {
    this.signal.throwIfAborted();
    if (this.pending || this.denied) throw new Error('本轮操作已拒绝或正在等待确认');
    const requestId = randomUUID();
    const allowed = await new Promise(resolve => {
      const abort = () => finish(false);
      const finish = approved => {
        clearTimeout(timer);
        this.signal.removeEventListener('abort',abort);
        this.pending = null;
        this.send('tool.confirmed',{requestId,approved});
        resolve(approved);
      };
      const timer = setTimeout(abort,120000);
      this.pending = {requestId,finish};
      this.signal.addEventListener('abort',abort,{once:true});
      this.send('tool.confirm',{requestId,...details});
    });
    this.signal.throwIfAborted();
    if (!allowed) {
      this.denied = true;
      throw new Error('用户拒绝或确认超时，未执行。停止调用外部操作并如实说明。');
    }
  }
  decide(id, approved) {
    if (this.pending && id === this.pending.requestId) this.pending.finish(approved === true);
  }
  async call(name, args) {
    this.signal.throwIfAborted();
    if (!this.catalog?.some(tool => tool.name === name)) throw new Error('未授权的工具');
    if (!args || typeof args !== 'object' || Array.isArray(args) || JSON.stringify(args).length > 32000)
      throw new Error('工具参数必须为对象且不超过 32000 字符');
    args = structuredClone(args);
    if (name === 'tools.describe') {
      const tool = this.mcp.tools.get(args.name);
      if (!tool) throw new Error('请使用清单中的完整 MCP 工具名称');
      return tool;
    }
    if (name.startsWith('mcp.')) {
      // Tool annotations are untrusted. Confirm even purportedly read-only calls.
      await this.confirm({name,action:this.statistics?'调用本机统计工具':'调用外部系统（可能写入数据）',
        target:this.statistics?'TECNO Buddy · MCP · 127.0.0.1':this.mcp.url,args});
      return this.mcp.call(name,args);
    }
    if (name === 'local.search') return search(this.root,args.query,this.signal);
    const write = name === 'local.write';
    const {target,version} = await fileInfo(this.root,args.path,write);
    if (name === 'local.read') {
      const offset = Number.isSafeInteger(args.offset) && args.offset > 0 ? args.offset : 0;
      const text = await readFile(target,'utf8');
      return {path:args.path,text:text.slice(offset,offset+5000),nextOffset:text.length>offset+5000 ? offset+5000 : null};
    }
    if (write && typeof args.content !== 'string') throw new Error('写入内容必须是字符串');
    const action = write ? version ? '覆盖文件' : '新建文件' : name === 'local.delete' ? '删除文件（改名暂存）' : '用记事本打开文件';
    await this.confirm({name,action,target,args});
    const verify = async () => {
      const now = await fileInfo(this.root,args.path,write);
      this.signal.throwIfAborted();
      if (now.version !== version) throw new Error('等待确认期间文件发生变化，已停止操作');
    };
    await verify();
    if (name === 'desktop.open') return openEditor(target);
    if (name === 'local.delete') {
      const backup = target + '.buddy-trash-' + randomUUID();
      await rename(target,backup);
      return {deleted:true,backup};
    }
    if (!write) throw new Error('未知文件操作');
    if (!version) await writeFile(target,args.content,{flag:'wx',mode:0o600});
    else {
      const tmp = join(dirname(target),'.buddy-' + randomUUID());
      await writeFile(tmp,args.content,{flag:'wx',mode:0o600});
      try { await verify(); await rename(tmp,target); }
      finally { await unlink(tmp).catch(()=>{}); }
    }
    return {written:true,path:args.path};
  }
  async close() {
    this.pending?.finish(false);
    await this.mcp?.close();
    this.endpoint?.close();
  }
}
