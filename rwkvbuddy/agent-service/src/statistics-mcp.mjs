import {createServer} from 'node:http';
import {randomUUID} from 'node:crypto';
import {once} from 'node:events';

// No shell, user code, filesystem or outbound network. One authenticated
// loopback endpoint is created for each check or conversation turn.
const tool={
  name:'statistics',description:'计算数字列表的数量、合计、平均值、最小值、最大值。输入 values 为数字数组。',
  inputSchema:{type:'object',properties:{values:{type:'array',items:{type:'number'},minItems:1,maxItems:1000}},
    required:['values'],additionalProperties:false},
};
function calculate({values}={}){
  if(!Array.isArray(values)||!values.length||values.length>1000||!values.every(Number.isFinite))throw Error();
  const sum=values.reduce((s,x)=>s+x,0);
  if(!Number.isFinite(sum))throw Error();
  return {count:values.length,sum,average:sum/values.length,min:Math.min(...values),max:Math.max(...values)};
}

export async function startStatistics(signal){
  signal.throwIfAborted();
  const token=randomUUID();
  let ready=false;
  const server=createServer(async(req,res)=>{
    const reject=code=>res.writeHead(code).end();
    if(req.method!=='POST'||req.url!=='/mcp'||req.headers.origin||
      req.headers.authorization!=='Bearer '+token)return reject(403);
    try{
      let size=0;
      const chunks=[];
      for await(const chunk of req){
        size+=chunk.length;
        if(size>65536)return reject(413);
        chunks.push(chunk);
      }
      const {method,id,params}=JSON.parse(Buffer.concat(chunks).toString());
      let result;
      if(method==='initialize'){
        result={protocolVersion:params.protocolVersion,capabilities:{tools:{}},serverInfo:{name:'buddy-statistics',version:'1.0.0'}};
      }else if(method==='notifications/initialized'){
        ready=true;
        return reject(202);
      }else if(ready && method==='tools/list')result={tools:[tool]};
      else if(ready && method==='tools/call' && params.name===tool.name){
        try {
          const stats=calculate(params.arguments);
          result={structuredContent:stats,content:[{type:'text',text:JSON.stringify(stats)}]};
        }catch{result={isError:true,content:[{type:'text',text:'请输入 1–1000 个有限数字'}]};}
      }else return reject(400);
      res.writeHead(200,{'Content-Type':'application/json'});
      res.end(JSON.stringify({jsonrpc:'2.0',id,result}));
    }catch{reject(400);}
  });
  const close=()=>{
    signal.removeEventListener('abort',close);
    server.close();
    server.closeAllConnections();
  };
  server.listen(0,'127.0.0.1');
  await once(server,'listening');
  if(signal.aborted){close();signal.throwIfAborted();}
  signal.addEventListener('abort',close,{once:true});
  return {url:'http://127.0.0.1:'+server.address().port+'/mcp',token,close};
}
