/* Aquanic WhatsApp receipt auto-send.
   Uses existing approved Document-header templates via whatsapp-center:
   settlement -> aquanic_customer_settlement_pdf_v2 (period_from/period_to)
   payment    -> aquanic_payment_received_pdf_v2 (payment_id)
   Idempotent: claim row in whatsapp_receipt_sends (unique idempotency_key)
   + localStorage guard. Never throws to caller; returns status object so
   UI can show fallback Share button. */
(function(){
'use strict';
function normalizePhone(raw){
  var d=String(raw||'').replace(/\D/g,'');
  if(d.length===11&&d[0]==='0')d=d.slice(1);
  if(d.length===10)d='91'+d;
  return /^91[6-9]\d{9}$/.test(d)?d:'';
}
function localKey(k){return 'aq-wa-receipt:'+k}
/* Supabase functions.invoke masks the server reason as the generic
   "Edge Function returned a non-2xx status code"; the real error is in
   error.context (the Response). Extract error/message/detail (JSON),
   then plain text, then HTTP status, so the user sees the actual cause. */
async function aqEdgeError(error,data,fallback){
  var detail=(data&&(data.error||data.message||data.detail))||'';
  if(detail&&typeof detail!=='string')detail=JSON.stringify(detail);
  var ctx=error&&error.context;
  if(!detail&&ctx&&typeof ctx.clone==='function'){
    try{var j=await ctx.clone().json();detail=(j&&(j.error||j.message||j.detail))||'';
      if(detail&&typeof detail!=='string')detail=JSON.stringify(detail)}catch(e){}
    if(!detail){try{var t=String(await ctx.clone().text()||'').trim();
      if(t&&t.length<=300&&t.charAt(0)!=='<')detail=t}catch(e){}}
  }
  if(!detail&&ctx&&ctx.status)detail='Server returned HTTP '+ctx.status+'.';
  if(!detail)detail=(error&&error.message)||fallback||'Request failed. Please try again.';
  var err=new Error(detail);
  err.status=(ctx&&ctx.status)||(error&&error.status)||null;
  err.code=(error&&error.code)||null;
  return err;
}
async function claim(db,key,meta){
  try{
    var ins=await db.from('whatsapp_receipt_sends').insert({
      idempotency_key:key,customer_id:meta.customerId||null,
      template_name:meta.template,recipient_number:meta.phone,
      status:'pending',detail:meta.detail||null}).select('id,status').single();
    if(!ins.error)return{ok:true,id:ins.data.id};
    var msg=String(ins.error.message||'');
    if(/duplicate|unique/i.test(msg)){
      var ex=await db.from('whatsapp_receipt_sends').select('id,status,updated_at')
        .eq('idempotency_key',key).maybeSingle();
      if(ex.data&&ex.data.status==='sent')return{ok:false,duplicate:true,status:'sent'};
      if(ex.data&&ex.data.status==='pending'&&Date.now()-new Date(ex.data.updated_at)<10*60*1000)
        return{ok:false,duplicate:true,status:'pending'};
      if(ex.data){ /* failed or stale pending: retry claim */
        await db.from('whatsapp_receipt_sends').update({status:'pending',error_message:null,updated_at:new Date().toISOString()}).eq('id',ex.data.id);
        return{ok:true,id:ex.data.id,retry:true};
      }
      return{ok:false,duplicate:true,status:'pending'};
    }
    return{ok:true,id:null,claimError:msg}; /* table missing etc: local guard still applies */
  }catch(e){return{ok:true,id:null,claimError:String(e&&e.message||e)}}
}
async function finish(db,id,status,error){
  if(!id)return;
  try{await db.from('whatsapp_receipt_sends').update({
    status:status,error_message:error||null,updated_at:new Date().toISOString()}).eq('id',id)}catch(e){}
}
/* opts: {db,customerId,phone,kind:'settlement'|'payment',key,
          periodFrom,periodTo,paymentId,detail} */
async function send(opts){
  opts=opts||{};
  var phone=normalizePhone(opts.phone);
  if(!opts.customerId)return{status:'skipped',reason:'No customer'};
  if(!phone)return{status:'skipped',reason:'Customer WhatsApp number missing/invalid — use Share PDF button'};
  var toggleType=opts.kind==='settlement'?'settlement_pdf':'payment_received';
  if(window.AquanicWaToggles&&opts.db){
    var enabled=await window.AquanicWaToggles.isEnabled(opts.db,toggleType);
    if(!enabled)return{status:'skipped',reason:'WhatsApp '+toggleType.replace('_',' ')+' is OFF in Settings — receipt not sent'};
  }
  var template=opts.kind==='settlement'
    ?'aquanic_customer_settlement_pdf_v2':'aquanic_payment_received_pdf_v2';
  var key=opts.key||(opts.kind+':'+opts.customerId+':'+(opts.paymentId||opts.periodTo||''));
  try{if(localStorage.getItem(localKey(key))==='sent')return{status:'duplicate',reason:'Already sent'};}catch(e){}
  var c=await claim(opts.db,key,{customerId:opts.customerId,template:template,phone:phone,detail:opts.detail});
  if(!c.ok)return{status:'duplicate',reason:'Already '+(c.status||'sent')+' — duplicate send blocked'};
  var body={action:'send',template_name:template,recipient_mode:'single',customer_id:Number(opts.customerId)};
  if(opts.kind==='settlement'){body.period_from=opts.periodFrom;body.period_to=opts.periodTo;}
  else body.payment_id=Number(opts.paymentId);
  try{
    var res=await opts.db.functions.invoke('whatsapp-center',{body:body});
    if(res.error)throw await aqEdgeError(res.error,res.data,'WhatsApp request failed');
    if(!res.data||!res.data.ok)throw new Error((res.data&&res.data.error)||'WhatsApp request failed');
    var r=res.data.result||{};
    if(r.skipped)throw new Error(r.reason||'Skipped by WhatsApp centre');
    try{localStorage.setItem(localKey(key),'sent')}catch(e){}
    await finish(opts.db,c.id,'sent',null);
    return{status:'sent',phone:phone,template:template};
  }catch(e){
    var msg=String(e&&e.message||e);
    await finish(opts.db,c.id,'failed',msg);
    return{status:'failed',reason:msg,phone:phone,template:template};
  }
}
window.AquanicWaReceipt={send:send,normalizePhone:normalizePhone};
})();
