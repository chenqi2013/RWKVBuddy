import {onDevice} from './src/inference-routing.mjs';
import {createHash} from 'node:crypto';
import {artifact,attachImage,saveArtifact} from './src/artifact-preview.mjs';
import {posterModels,studioModels} from './src/poster-models.mjs';
import { isVideo,probeVideo,inspectReference } from './src/media-creator.mjs';
import { imageProfile, requestCloudImage } from './src/cloud-images.mjs';
import { inspectAttachment } from './src/attachments.mjs';
import readline from 'node:readline';
import { mkdirSync, existsSync, readFileSync, copyFileSync, writeFileSync, renameSync, rmSync, lstatSync } from 'node:fs';
import { join, resolve, dirname, extname, relative, sep, isAbsolute, basename } from 'node:path';
import { homedir, tmpdir } from 'node:os';
import { mkdtempSync, realpathSync } from 'node:fs';
import { AgentRun } from './src/engine.mjs';
import { ExternalTools } from './src/external-tools.mjs';
import { conversationContext, HISTORY_DEPTH } from './src/conversation.mjs';
import { reusePageAnswer } from './src/webpage-intent.mjs';
import { serviceRoot } from './src/runtime.mjs';
import { documentReaderInfo } from './src/document-limits.mjs';
import { connection, listModels } from './src/connection.mjs';
import { Provider } from './src/provider.mjs';
import { Pool } from './src/runtime.mjs';
import { defaultConnection } from './src/defaults.mjs';
import { promptWorkspace } from './src/project-workspace.mjs';
import { LocalModels } from './src/local-model.mjs';
import { HistoryStore } from './src/history-store.mjs';
import { savedGenerationStatus } from './src/run-status.mjs';
import { contentCoverage } from './src/content-coverage.mjs';
import { GufoBackend } from './src/gufo-backend.mjs';
import { detectRwkv, workerEndpoint } from './src/rwkv-worker.mjs';
import { RwkvHtml } from './src/rwkv-html.mjs';
import { spawn } from 'node:child_process';
import { pathToFileURL } from 'node:url';

const legacyMacRoot = join(homedir(), '.local', 'share', 'RWKVBuddy', 'runs');
let dataRoot = process.env.RWKVBUDDY_DATA_DIR || (process.platform === 'darwin' && existsSync(legacyMacRoot) ? legacyMacRoot :
  join(process.env.APPDATA || join(homedir(), ...(process.platform === 'darwin' ? ['Library', 'Application Support'] : ['.local', 'share'])), 'RWKVBuddy', 'runs'));
mkdirSync(dataRoot, { recursive: true });
// One-time machine-local credential import; never bundled with the app or logged in runs.
const cloudBootstrapPath = join(dirname(dataRoot), 'cloud-connection.pending.json');
let cloudBootstrap;
try {
  const profile = JSON.parse(readFileSync(cloudBootstrapPath, 'utf8'));
  if (profile.id === 'rwkv-cloud-shenzhen' && typeof profile.apiKey === 'string') cloudBootstrap = profile;
} catch {}
let pinsPath = join(dataRoot, 'pinned-runs.json');
let savedPins = [];
try {
  const value = JSON.parse(readFileSync(pinsPath, 'utf8'));
  if (Array.isArray(value)) savedPins = value.filter(id => typeof id === 'string');
} catch {}
let pinnedRuns = new Set(savedPins);
function savePins() {
  writeFileSync(`${pinsPath}.tmp`, JSON.stringify([...pinnedRuns]));
  renameSync(`${pinsPath}.tmp`, pinsPath);
}
let active;
let activePromise;
let shuttingDown = false;
const send = (event) => { if (!process.stdout.destroyed) process.stdout.write(`${JSON.stringify(event)}\n`); };
const localModels = new LocalModels(dataRoot, payload => send({ type: 'local.models', payload }));
const backend = new GufoBackend(join(dirname(dataRoot), 'gufo-backend'), payload => send({ type: 'backend.state', payload }));
let historyStore = new HistoryStore(dataRoot);
const normalSession = {dataRoot,historyStore,pinnedRuns};
let demoRoot;
function switchExhibition(action) {
  if (active) throw new Error('请先停止当前任务');
  if (!['enter','reset','exit'].includes(action) || (action==='enter')===Boolean(demoRoot))
    throw new Error('当前演示状态不允许此操作');
  const parent=realpathSync(tmpdir());
  if(demoRoot){
    // Only a directory created by this process, never a client-supplied path.
    if(dirname(demoRoot)!==parent || !/^buddy-expo-[a-zA-Z0-9]{6}$/.test(basename(demoRoot)) ||
       lstatSync(demoRoot).isSymbolicLink() || realpathSync(demoRoot)!==demoRoot)
      throw new Error('演示目录已变化，停止清理');
    rmSync(demoRoot,{recursive:true,maxRetries:3});
    demoRoot=undefined;
    ({dataRoot,historyStore,pinnedRuns}=normalSession);
    pinsPath=join(dataRoot,'pinned-runs.json');
  }
  if(action!=='exit'){
    demoRoot=mkdtempSync(join(parent,'buddy-expo-'));
    dataRoot=demoRoot;
    historyStore=new HistoryStore(dataRoot);
    pinnedRuns=new Set();
    pinsPath=join(dataRoot,'pinned-runs.json');
  }
}
const savedRun = (id) => {
  if (typeof id !== 'string' || !/^[a-f0-9-]{36}$/.test(id)) throw new Error('无效任务 ID');
  const state = JSON.parse(readFileSync(join(dataRoot, id, 'run.json'), 'utf8'));
  if (state.status === 'running' && active?.id !== id) {
    state.status = 'interrupted';
    state.error = '上次运行已中断；已保存成果仍可查看，可重新发起任务。';
  }
  state.status = savedGenerationStatus(state);
  if (state.coverage) state.coverage = contentCoverage(state.coverage);
  return state;
};
function history() {
  return historyStore.list({ pinned: pinnedRuns, activeId: active?.id });
}
function htmlDocument(state, fileId) {
  const file = state.deliverables?.find(item => item.id === fileId && item.format === 'html');
  if (!file || typeof file.name !== 'string' || basename(file.name) !== file.name ||
      /[\\/]/.test(file.name) || extname(file.name).toLowerCase() !== '.html') throw new Error('找不到该网页');
  const outputs = join(dataRoot, state.id, 'outputs');
  if (lstatSync(outputs).isSymbolicLink()) throw new Error('网页目录无效');
  const target = join(outputs, file.name);
  if (!existsSync(target)) throw new Error('网页文件不存在，请重新生成网页');
  const stat = lstatSync(target);
  if (!stat.isFile() || stat.isSymbolicLink()) throw new Error('网页文件无效');
  if (stat.size > 2 * 1024 * 1024) throw new Error('网页超过预览上限（2 MB），可下载后查看');
  const data=readFileSync(target);
  if(file.hash && createHash('sha256').update(data).digest('hex')!==file.hash)throw Error('文件已更改，请使用原始版本');
  return { file, html: data.toString('utf8') };
}
let externalProbes=new AbortController();
function processCommand(command) {
  if (shuttingDown) return;
  try {
    switch (command.type) {
      case 'exhibition': {
        let error;
        try { switchExhibition(command.action); } catch(e) { error=e.message; }
        send({type:'exhibition.result',payload:{requestId:command.requestId,enabled:Boolean(demoRoot),runs:history(),error}});
        break;
      }
      case 'probes.cancelExternal':
        externalProbes.abort();
        externalProbes=new AbortController();
        break;
      case 'tools.test': {
        const requestId = command.requestId;
        void (async () => {
          let tools;
          try {
            const timeout=AbortSignal.timeout(25000);
            tools = new ExternalTools(command.options, command.options?.url ? AbortSignal.any([timeout,externalProbes.signal]) : timeout);
            const catalog = await tools.discover();
            send({type:'tools.result',payload:{requestId,ok:true,tools:catalog.map(tool=>tool.name)}});
          } catch (error) {
            send({type:'tools.result',payload:{requestId,ok:false,summary:error.message}});
          } finally { await tools?.close(); }
        })();
        break;
      }
      case 'tool.decision':
        if (active && active.id === command.runId) active.extensions?.decide(command.requestId,command.approved);
        break;
      case 'cloud.bootstrap.complete':
        if (cloudBootstrap) { rmSync(cloudBootstrapPath, { force: true }); cloudBootstrap = undefined; }
        break;
      case 'worker.detect':
        void detectRwkv().then(profile => send({ type: 'worker.result', payload: { requestId: command.requestId, ok: true, profile } }))
          .catch(error => send({ type: 'worker.result', payload: { requestId: command.requestId, ok: false, summary: error.message } }));
        break;
      case 'backend.deploy':
      case 'backend.start':
      case 'backend.repair':
      case 'backend.stop': {
        void (async () => {
          try {
            if (active) throw new Error('请先等待当前任务完成或停止任务，再操作推理后端');
            const profile = command.type === 'backend.deploy' ? await backend.deploy(command.options || {})
              : command.type === 'backend.start' ? await backend.start() : command.type === 'backend.repair' ? await backend.repairAccess() : (await backend.stop(), null);
            send({ type: 'backend.result', payload: { requestId: command.requestId, ok: true, profile } });
          } catch (error) { send({ type: 'backend.result', payload: { requestId: command.requestId, ok: false, summary: error.message } }); }
        })();
        break;
      }
      case 'backend.cancel': backend.cancel(); break;
      case 'local.list': localModels.publish(); break;
      case 'local.import':
      case 'local.load':
      case 'local.stop':
      case 'local.remove': {
        void (async () => {
          try {
            if (active && command.type !== 'local.import') throw new Error('请先停止当前任务，再切换或卸载模型');
            let model;
            let profile;
            if (command.type === 'local.import') model = await localModels.import(command.path);
            if (command.type === 'local.load') profile = await localModels.load(command.modelId);
            if (command.type === 'local.stop') await localModels.stop();
            if (command.type === 'local.remove') await localModels.remove(command.modelId);
            send({ type: 'local.result', payload: { requestId: command.requestId, ok: true, model, profile } });
          } catch (error) {
            send({ type: 'local.result', payload: { requestId: command.requestId, ok: false, summary: error.message } });
          }
        })();
        break;
      }
      case 'artifact': {
        const reply=result=>send({type:'artifact.result',payload:{requestId:command.requestId,...result}});
        try {
          const run=savedRun(command.runId);
          if(command.action==='attachImage')reply({file:attachImage(dataRoot,run,command.path)});
          else void artifact(dataRoot,run,command).then(reply,e=>reply({error:e.message}));
        }
        catch(e){reply({error:e.message});}
        break;
      }
      case 'attachment.inspect': {
        const reply=data=>send({type:'attachment.result',payload:{requestId:command.requestId,...data}});
        const inspection=command.mediaImage ? inspectReference(command.path) :
          isVideo(command.path)?probeVideo(command.path):inspectAttachment(command.path);
        void inspection.then(result=>reply(result),e=>reply({error:e.message}));
        break;
      }
      case 'run.rename': {
        const run=savedRun(command.runId);
        if(active?.id===run.id || !command.title?.trim())throw new Error('请在任务结束后输入有效标题');
        run.title=command.title.trim().slice(0,100);
        run.titleUpdatedAt=new Date().toISOString();
        const path=join(dataRoot,run.id,'run.json');
        writeFileSync(path+'.rename',JSON.stringify(run));
        renameSync(path+'.rename',path);
        send({type:'history',payload:{runs:history()}});
        break;
      }
      case 'takeover': {
        if(active && active.state.routing?.mode!=='edge') {
          active.takeover=command.reason||'转至本地处理';
          active.cancel();
        }
        break;
      }
      case 'history': send({ type: 'history', payload: { runs: history() } }); break;
      case 'run.pin': {
        const run=savedRun(command.runId);
        history();
        if (typeof command.pinned !== 'boolean') throw new Error('置顶状态无效');
        for(const member of historyStore.members(run))pinnedRuns.delete(member.id);
        const key=run.conversationId||run.id;
        if (command.pinned) pinnedRuns.add(key); else pinnedRuns.delete(key);
        savePins();
        send({ type: 'history', payload: { runs: history() } });
        break;
      }
      case 'conversation.delete':
      case 'run.delete': {
        const target=savedRun(command.runId);
        const key=target.conversationId||target.id;
        if(active && (active.state.conversationId||active.id)===key)throw new Error('请先停止正在运行的任务，再删除');
        history();
        const members=historyStore.members(target);
        if(!members.length || (command.type==='run.delete' && members.length!==1) ||
          (command.type==='conversation.delete' && (members.length!==command.turnCount || members[0].id!==target.id)))
          throw new Error('会话轮次已变化，请刷新历史并重新确认删除');
        // Verify every member on disk before deleting anything. Never trust paths in the index.
        for(const {id} of members){
          const run=savedRun(id);
          if(run.id!==id || (run.conversationId||id)!==key || lstatSync(join(dataRoot,id)).isSymbolicLink())
            throw new Error('会话目录或版本无效');
        }
        for(const {id} of members){
          rmSync(join(dataRoot,id),{recursive:true});
          pinnedRuns.delete(id);
        }
        pinnedRuns.delete(key);
        savePins();
        send({type:'run.deleted',payload:{runId:target.id,conversationId:key}});
        send({type:'history',payload:{runs:history()}});
        break;
      }
      case 'load': {
        const run = savedRun(command.runId);
        const turns = [];
        let parent = run.parentRunId;
        // Keep the UI history complete even when the model context is bounded.
        const visited=new Set([run.id]);
        while (parent && !visited.has(parent)) {
          visited.add(parent);
          try {
            const previous = savedRun(parent);
            if((previous.conversationId||previous.id)!==(run.conversationId||run.id) && run.conversationId && previous.conversationId)break;
            if(turns.length>=HISTORY_DEPTH){
              previous.events=[];
              previous.traces=(previous.traces||[]).map(({input,output,context,...t})=>({...t,context:{route:context?.route},input:{location:input?.location}}));
            }
            turns.unshift({ createdAt:previous.createdAt,conversationId:previous.conversationId,workspace:previous.workspace,sourceMode:previous.sourceMode,selectedFiles:previous.selectedFiles,
              coverage:previous.coverage,attachments:previous.attachments,media:previous.media,routing:previous.routing,projectInfo:previous.projectInfo,revision:previous.revision,draft:previous.draft,persona:previous.persona,clarification:previous.clarification,
              htmlGeneration:previous.htmlGeneration,failedFiles:previous.failedFiles,error:previous.error,privateData:previous.privateData,id: previous.id, question: previous.question, answer: previous.answer, report: previous.report, status: previous.status, deliverables: previous.deliverables || [], traces: previous.traces || [], events: previous.events || [], team: previous.team || null, messages: previous.messages || [], tasks: previous.tasks || {}, assignmentSummary: previous.assignmentSummary || '' });
            parent = previous.parentRunId;
          } catch { break; }
        }
        history();
        const members=historyStore.members(run);
        const branches=members.filter(r=>!visited.has(r.id)).map(({id,question,createdAt})=>({id,question,createdAt}));
        send({ type: 'run.loaded', payload: { run, turns, latestId:members[0]?.id||run.id,branches } }); break;
      }
      case 'connection.test': {
        const id = command.requestId;
        const probeSignal=onDevice(command.config)&&command.config?.executionLocation!=='cloud'?new AbortController().signal:externalProbes.signal;
        const deadline=ms=>AbortSignal.any([probeSignal,AbortSignal.timeout(ms)]);
        void (async () => {
          try {
            const start = Date.now();
            if (command.generate && command.config?.executionLocation === 'cloud' && imageProfile(command.config)) {
              if (!command.confirmImageTest) throw Error('测试生图可能产生费用，请先确认');
              await requestCloudImage(command.config, 'A single blue circle on a white background.', deadline(180000));
              send({ type:'connection.result',payload:{requestId:id,ok:true,generation:true,
                latencyMs:Date.now()-start,summary:'云端生图测试通过，已收到图片'} });
              return;
            }
            if (command.config?.workerBatch === true && command.generate) {
              await new RwkvHtml(command.config).generate('制作连接测试页面', '连接测试成功。', deadline(180000));
              send({ type: 'connection.result', payload: { requestId: id, ok: true, generation: true, latencyMs: Date.now() - start,
                summary: 'RWKV 网页生成测试通过，已收到完整 HTML' } });
              return;
            }
            localModels.assertReady(command.config);
            backend.assertReady(command.config);
            if (command.generate) {
              const cloud = command.config?.executionLocation === 'cloud';
              const provider = new Provider({ ...command.config, maxTokens: cloud ? 2048 : 256 }, new Pool(1), localModels);
              const answer = await provider.generate('连接测试。仅返回 {"ok":true}。', {},
                deadline(command.config?.inferenceMode === 'local' ? 120000 : cloud ? 25000 : 20000));
              if (answer.ok !== true) throw new Error('服务已响应，但生成测试未返回预期的 JSON');
              send({ type: 'connection.result', payload: { requestId: id, ok: true, generation: true,
                latencyMs: Date.now() - start, summary: '生成测试通过，服务已返回有效回答' } });
            } else {
              const result = command.config?.localModelId
                ? { models: [command.config.model], summary: '本地原生模型已就绪' }
                : await listModels(command.config,command.healthOnly?deadline(5000):probeSignal);
              send({ type: 'connection.result', payload: { requestId: id, ok: true, ...result } });
            }
          } catch (error) {
            send({ type: 'connection.result', payload: { requestId: id, ok: false, summary: error.message,
              ...(!command.generate && error.code === 'MODEL_LIST_UNAVAILABLE' ? { listUnavailable: true } : {}) } });
          }
        })();
        break;
      }
      case 'run': {
        if(Boolean(command.exhibition)!==Boolean(demoRoot))throw new Error('演示会话已切换，请重试');
        if (active) throw new Error('已有任务运行中，请先取消或等待完成');
        if (typeof command.question !== 'string' || !command.question.trim() || command.question.length > 8000) throw new Error('请输入 1–8000 字的任务指令');
        if (command.routing?.deviceOnly && command.team?.members?.length<2)throw new Error('请选择 2–6 位专家');
        delete command.mediaParent;
        delete command.completedTools;
        delete command.resumePages;
        if(command.revision){
          const original=savedRun(command.revision);
          if(!command.parentRunId || (original.conversationId||original.id)!==(savedRun(command.parentRunId).conversationId||command.parentRunId)) throw new Error('无效历史版本');
          if(original.privateData)command.privateData=true;
          const path=join(dataRoot,original.id,'inputs.snapshot.json');
          if(existsSync(path))command.reuseSnapshot=path;
          command.reuseInputs=false;
        }
        if (command.parentRunId) {
          const parent = savedRun(command.parentRunId);
          if(command.takeover || command.pageOnly || command.retryRole || (command.routing?.deviceOnly && command.team && /(?:^|\s)@(?!全体(?:\s|[，。！？、:：;；]|$))/u.test(command.question))) {
            const base = command.revision ? savedRun(command.revision) : parent;
            if(base.team && command.team && base.team.members.map(m=>m.id).join(',')===command.team.members.map(m=>m.id).join(',')){
              command.resumeTeam=base;
            }
            if(command.retryRole && !command.resumeTeam?.messages?.some(m=>m.roleId===command.retryRole && m.roleId!=='host' && m.status==='failed'))throw new Error('未找到需要重试的失败专家');
            if(command.takeover){
              if(base.id!==parent.id || command.routing?.mode!=='edge'|| !command.routing?.deviceOnly ||
                base.question!==command.question.trim() || base.status!=='pending')
                throw new Error('接管需从待处理的原任务在本机继续');
              command.completedTools=base.completedTools;
              if(base.usedExternalTools)delete command.extensions;
            }
            const stage=base.htmlGeneration;
            if(base.answer && command.pageOnly)command.pageSourceAnswer=base.answer;
            if(command.takeover && base.answer && (stage?.decision?.generate ||
              ['running','failed','partial','cancelled'].includes(stage?.status))){
              if(!command.htmlConfig)throw new Error('请先配置本机网页模型，再继续生成网页');
              command.pageSourceAnswer=base.answer;
              command.htmlPageCount=stage.pageCount??command.htmlPageCount;
              command.htmlBindData=stage.dataBindingEnabled??command.htmlBindData;
              command.resumePages=(stage.pages||[]).slice(0,5).map(page=>{
                if(page.status!=='completed' || !page.fileId)return null;
                try {
                  const {html}=htmlDocument(base,page.fileId);
                  return {html,model:page.model,from:base.id};
                } catch { return null; } // Missing or modified output must be regenerated.
              });
            }
          }
          if(parent.privateData)command.privateData=true;
          if(command.media){
            // Replaying an edit starts from its input, not its already edited output.
            const original=command.revision && savedRun(command.revision);
            const baseId=original ? original.mediaParentId ?? original.parentRunId : parent.id;
            const base=baseId===parent.id?parent:baseId && savedRun(baseId);
            command.context=null;
            if(!command.newMediaInput && base?.media && Array.isArray(base.selectedFiles) &&
                JSON.stringify(base.selectedFiles)===JSON.stringify(command.selectedFiles) &&
                (base.conversationId||base.id)===(parent.conversationId||parent.id)){
              command.context=conversationContext(base,savedRun,command);
              command.mediaParent={id:base.id,artwork:base.artwork,
                deliverables:base.deliverables?.filter(f=>!f.imported&&f.format==='png')||[]};
            }
          }else command.context = conversationContext(parent, savedRun, command);
          if(command.revision && command.team && command.retryRole)command.context={...command.context,discussion:[]};
          command.conversationId = parent.conversationId || parent.id;
          if (command.reuseInputs) {
            if (!command.team && command.htmlConfig && command.outputMode !== 'files' && reusePageAnswer(command.question, parent))
              command.pageSourceAnswer = parent.answer;
            const outputSnapshot = join(dataRoot, parent.id, 'outputs.snapshot.json');
            const previousSnapshot = existsSync(outputSnapshot) ? outputSnapshot : join(dataRoot, parent.id, 'inputs.snapshot.json');
            if (!existsSync(previousSnapshot)&&!command.takeover&&!command.revision&&!parent.media?.cloud) throw new Error('该历史任务缺少可复用资料，请重新添加文件');
            if(existsSync(previousSnapshot))command.reuseSnapshot = previousSnapshot;
            command.sourceMode = parent.sourceMode || 'directory';
            command.selectedFiles = parent.selectedFiles || [];
            command.workspace = parent.workspace || '';
            if (parent.media?.cloud) {
              command.selectedFiles = [];
              command.sourceMode = 'text';
              command.workspace = '';
              delete command.reuseSnapshot;
            }
          }
        }
        if(command.privateData && command.routing?.mode==='cloud') throw new Error('敏感会话不能发送至云端');
        if (!command.media && promptWorkspace(command.question)) {
          command.sourceMode = 'text';
        }
        if (command.sourceMode === 'files') {
          if (!Array.isArray(command.selectedFiles) || !command.selectedFiles.length || command.selectedFiles.length > 10 ||
              command.selectedFiles.some((path) => typeof path !== 'string' || !path.trim() || path.length > 32767)) throw new Error('请选择 1–10 个有效文件');
        } else if (command.sourceMode !== 'text' && (typeof command.workspace !== 'string' || !command.workspace.trim())) throw new Error('请选择工作目录');
        if (!['local', 'rwkv'].includes(command.mode)) throw new Error('请选择有效执行模式');
        if (command.mode === 'rwkv') {
          const htmlConfig = command.htmlConfig || command.workerConfig;
          if (htmlConfig) {
            workerEndpoint(htmlConfig);
            if (typeof htmlConfig.model !== 'string' || !htmlConfig.model.trim()) throw new Error('请选择 RWKV 网页模型');
          }
          if (!command.config?.localModelId) connection(command.config);
          localModels.assertReady(command.config);
          backend.assertReady(command.config);
        }
        active = new AgentRun({ ...command, workspace: ['files', 'text'].includes(command.sourceMode) ? '' : resolve(command.workspace) }, dataRoot, send, { nativeModels: localModels });
        activePromise = active.execute().catch(() => send({ type: 'service.error', payload: { message: '运行记录写入失败，请检查用户数据目录权限' } })).finally(() => {
          active = null; activePromise = null;
          send({ type: 'history', payload: { runs: history() } });
        });
        break;
      }
      case 'cancel': if (active && (!command.runId || command.runId === active.id)) active.cancel('client'); break;
      case 'html.retry': {
        if (active) throw new Error('请先等待当前任务完成');
        const state = savedRun(command.runId);
        if (!state.answer?.trim() || state.status === 'running') throw new Error('分析尚未完成');
        if (!command.htmlConfig?.model) throw new Error('请先配置 RWKV 网页模型');
        workerEndpoint(command.htmlConfig);
        active = AgentRun.resumeHtml(state, join(dataRoot, state.id), send, command.htmlConfig, { price: command.price, config: command.config, routing: command.routing, htmlPageCount: command.htmlPageCount,htmlMaxCharacters:command.htmlMaxCharacters,htmlBindData:command.htmlBindData, nativeModels: localModels });
        activePromise = active.retryHtml().catch(error => send({ type: 'service.error', payload: { message: error.message } })).finally(() => {
          active = null; activePromise = null; send({ type: 'history', payload: { runs: history() } });
        });
        break;
      }
      case 'html.preview.read': {
        const state = savedRun(command.runId);
        const pages = state.htmlGeneration?.pages || [{fileId: state.htmlGeneration?.fileId}];
        for (const page of pages) {
        const file = state.deliverables?.find(item => item.id === page.fileId && item.format === 'html');
        if (!file) continue;
        const { html } = htmlDocument(state, file.id);
        send({ type: 'html.preview', runId: state.id, payload: { pageIndex: page.pageIndex || 0, html, verified: true } });
        }
        break;
      }
      case 'html.document.read': {
        try {
          const state = savedRun(command.runId);
          const document = htmlDocument(state, command.fileId);
          const stage = state.htmlGeneration;
          const page = stage?.pages?.find(item => item.fileId === command.fileId) || stage;
          send({ type: 'html.document.result', payload: { requestId: command.requestId, ok: true,
            runId: state.id, ...document, contentMode: page?.contentMode || 'free-html' } });
        } catch (error) {
          send({ type: 'html.document.result', payload: { requestId: command.requestId, ok: false, summary: `打开网页失败：${error.message}` } });
        }
        break;
      }
      case 'html.open': {
        const state = savedRun(command.runId);
        const file = state.deliverables?.find(item => item.id === command.fileId && item.format === 'html');
        if (!file || basename(file.name) !== file.name) throw new Error('找不到该网页');
        const target = join(dataRoot, state.id, 'outputs', file.name);
        if (!existsSync(target)) throw new Error('网页文件不存在');
        const url = pathToFileURL(target).href;
        const child = process.platform === 'win32' ? spawn('rundll32.exe', ['url.dll,FileProtocolHandler', url], { windowsHide: true })
          : spawn(process.platform === 'darwin' ? 'open' : 'xdg-open', [url], { stdio: 'ignore' });
        child.on('error', error => send({ type: 'service.error', payload: { message: `打开网页失败：${error.message}` } }));
        child.unref(); break;
      }
      case 'export.file': {
        const run = savedRun(command.runId);
        const file = run.deliverables?.find((item) => item.id === command.fileId);
        if (!file) throw new Error('找不到该成果文件');
        const target = resolve(command.path || '');
        if (extname(target).toLowerCase() !== extname(file.name).toLowerCase()) throw new Error('保存格式必须与成果文件一致');
        const inside = relative(resolve(dataRoot), target);
        if (inside === '' || (!isAbsolute(inside) && inside !== '..' && !inside.startsWith(`..${sep}`))) {
          throw new Error('请将文件保存到任务数据目录之外');
        }
        mkdirSync(dirname(target), { recursive: true });
        const result=saveArtifact(dataRoot,run,file,{directory:dirname(target),name:basename(target)});
        if(result.exists)throw new Error('同名文件已存在，请选择其他名称');
        send({ type: 'file.exported', payload: { path: target } });
        break;
      }
      case 'export.trace': {
        const run = savedRun(command.runId);
        const target = resolve(command.path || '');
        if (!target.toLowerCase().endsWith('.json')) throw new Error('请选择 .json 轨迹路径');
        if (target.startsWith(resolve(dataRoot) + '\\') || target.startsWith(resolve(dataRoot) + '/')) throw new Error('请将轨迹导出到任务数据目录之外');
        mkdirSync(dirname(target), { recursive: true });
        writeFileSync(target, JSON.stringify({ version: 1, runId: run.id, question: run.question,
          status: run.status, traces: run.traces, events: run.events }, null, 2));
        send({ type: 'trace.exported', payload: { path: target } });
        break;
      }
      case 'export': {
        const run = savedRun(command.runId);
        if (!run.reportPath || !existsSync(run.reportPath)) throw new Error('此任务还没有报告');
        const target = resolve(command.path || '');
        if (!target.toLowerCase().endsWith('.md')) throw new Error('请选择 .md 报告路径');
        if (target !== run.reportPath) { mkdirSync(dirname(target), { recursive: true }); copyFileSync(run.reportPath, target); }
        send({ type: 'report.exported', payload: { path: target } });
        break;
      }
      case 'shutdown': void shutdown(); break;
      default: throw new Error('未知本地服务命令');
    }
  } catch (error) { send({ type: 'service.error', payload: { message: error.message } }); }
}
async function shutdown() {
  if (shuttingDown) return;
  shuttingDown = true;
  active?.cancel('shutdown');
  const backendClosed = backend.close();
  if (activePromise) await activePromise;
  if(demoRoot)try { switchExhibition('exit'); } catch(e){console.error(e.message);}
  await localModels.close();
  await backendClosed;
  process.exitCode = 0;
  input.close();
  process.stdin.destroy();
}
const input = readline.createInterface({ input: process.stdin, crlfDelay: Infinity });
input.on('line', (line) => {
  if (line.length > 1024 * 1024) { send({ type: 'service.error', payload: { message: '命令超过大小限制' } }); return; }
  try { processCommand(JSON.parse(line)); }
  catch { send({ type: 'service.error', payload: { message: '无效 JSON 命令' } }); }
});
input.on('close', () => { if (!shuttingDown) void shutdown(); });
process.on('SIGTERM', () => { void shutdown(); });
process.on('SIGINT', () => { void shutdown(); });
process.stdout.on('error', () => { void shutdown(); });
send({ type: 'service.ready', payload: {
  protocolVersion: 1, sampleWorkspace: join(serviceRoot, 'fixtures'), dataRoot,
  documentReader: documentReaderInfo(serviceRoot), posterModels:posterModels(), studioModels:studioModels(),
  baseUrl: process.env.FOREMAN_BASE_URL || defaultConnection.baseUrl,
  model: process.env.FOREMAN_MODEL || defaultConnection.model,
  defaultConnection, hasEnvironmentCredentials: Boolean(process.env.FOREMAN_PASSWORD),
  ...(cloudBootstrap ? { cloudBootstrap } : {}),
  runs: history(),
  localModels: localModels.snapshot(),
  backend: backend.snapshot(),
} });
