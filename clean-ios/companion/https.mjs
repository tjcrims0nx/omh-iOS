import {createServer} from 'node:https';
import {request} from 'node:http';
import {timingSafeEqual} from 'node:crypto';
import {readFileSync} from 'node:fs';
import {pathToFileURL} from 'node:url';

const headers = ['accept','content-type','content-length','x-omh-csrf','x-omh-attachments'];
const allowedPost = new Set(['/api/chat','/api/analysis']);
export function makeCompanion({key,cert,token,upstreamPort}) {
 if (!/^[A-Za-z0-9_-]{32,128}$/.test(token)) throw new Error('A URL-safe token of 32–128 characters is required');
 if (!Number.isSafeInteger(upstreamPort)||upstreamPort<1||upstreamPort>65535) throw new Error('Invalid dashboard port');
 const signed = Buffer.from('Basic '+Buffer.from('omh:'+token).toString('base64'));
 const upstream = '127.0.0.1:'+upstreamPort;
 const origin = 'http://'+upstream;
 return createServer({key,cert,minVersion:'TLSv1.2'}, (req,res)=>{
  const stop=(code,extra={})=>{res.writeHead(code,{'cache-control':'no-store',...extra});res.end();};
  const supplied=Buffer.from(req.headers.authorization??'');
  if(supplied.length!==signed.length||!timingSafeEqual(supplied,signed)) return stop(401,{'www-authenticate':'Basic realm="OpenMind Harness", charset="UTF-8"'});
  if(!req.url?.startsWith('/')||req.url.startsWith('//')||req.url.includes('\\')) return stop(400);
  const url=new URL(req.url,'https://localhost');
  if(!['GET','HEAD','POST'].includes(req.method))return stop(405);
  if(req.method==='POST'){
    if(!allowedPost.has(url.pathname)) return stop(403);
    if(req.headers.origin!=='https://'+req.headers.host) return stop(403);
  }
  if(url.pathname.startsWith('/api/')&&!['/api/chat','/api/session','/api/state','/api/analysis'].includes(url.pathname))return stop(403);
  const forward={host:upstream};
  for(const h of headers)if(typeof req.headers[h]==='string')forward[h]=req.headers[h];
  if(req.method==='POST')forward.origin=origin;
  const proxy=request({hostname:'127.0.0.1',port:upstreamPort,method:req.method,path:url.pathname+url.search,headers:forward}, upstreamResponse=>{
    if((upstreamResponse.statusCode??500)>=300&&(upstreamResponse.statusCode??500)<400){upstreamResponse.resume();return stop(502);}
    const out={...upstreamResponse.headers,'cache-control':'no-store','strict-transport-security':'max-age=31536000'};
    delete out.connection; delete out['set-cookie']; delete out['transfer-encoding']; delete out['www-authenticate'];
    res.writeHead(upstreamResponse.statusCode??502,out);
    upstreamResponse.pipe(res);
  });
  proxy.setTimeout(180_000,()=>proxy.destroy(new Error('Dashboard timed out')));
  res.on('close',()=>{if(!res.writableEnded)proxy.destroy();});
  req.on('aborted',()=>proxy.destroy());
  proxy.once('error',()=>{if(!res.headersSent)stop(502);else res.destroy();});
  req.pipe(proxy);
 });
}

if(process.argv[1]&&pathToFileURL(process.argv[1]).href===import.meta.url){
 const e=process.env;
 const server=makeCompanion({key:readFileSync(e.OMH_IPHONE_TLS_KEY),cert:readFileSync(e.OMH_IPHONE_TLS_CERT),
  token:readFileSync(e.OMH_IPHONE_TOKEN_FILE,'utf8').trim(),upstreamPort:Number(e.OMH_DASHBOARD_PORT??4177)});
 server.listen(Number(e.OMH_IPHONE_PORT??4443),e.OMH_IPHONE_BIND??'127.0.0.1');
}
