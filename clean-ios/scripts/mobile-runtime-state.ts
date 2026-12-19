// Mobile RuntimeView uses this bounded replay only for a read-only same-origin GET.
// The caller owns lifetime and must abort on unmount and before replacing a request.
async function readMobileRuntimeState<T>(
 headers: HeadersInit, lifetime: AbortSignal, timeoutMs = 12_000,
): Promise<T> {
 for(let attempt=0;attempt<2;attempt++){
  if(lifetime.aborted)throw new DOMException('Runtime request cancelled.','AbortError');
  const request=new AbortController();
  const cancel=()=>request.abort();
  lifetime.addEventListener('abort',cancel,{once:true});
  let timedOut=false;
  const timer=setTimeout(()=>{timedOut=true;request.abort();},timeoutMs);
  try{
   const response=await fetch('/api/state',{headers,signal:request.signal});
   if(!response.ok)throw Error(response.status===503?
    'Remote Harness runtime is not connected. Chat may still work.':
    'Runtime request failed (HTTP '+response.status+').');
   return await response.json() as T;
  }catch(error){
   if(lifetime.aborted||!timedOut)throw error;
   if(attempt===1)throw Error('Runtime request timed out. Check the connection and retry.');
  }finally{
   clearTimeout(timer);
   lifetime.removeEventListener('abort',cancel);
  }
 }
 throw Error('Runtime request timed out. Check the connection and retry.');
}
