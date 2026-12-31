/* Aquanic unified receipt — same format for settlement, single-order and
   collection/payment receipts. Table: Date | Order | Jar type | Qty |
   Amount | Handling | Credit | Paid, then Total -> Less credit ->
   Total payable -> Paid -> Balance. Handling is included in Amount. */
(function(){
'use strict';
var esc=function(v){return String(v==null?'':v).replace(/[&<>"']/g,function(c){return{'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]})};
var num=function(v){var n=Number(v);return isFinite(n)?n:0};
var money=function(v){return '₹'+num(v).toLocaleString('en-IN',{minimumFractionDigits:2,maximumFractionDigits:2})};
var modeLabel=function(m){m=String(m||'').toLowerCase();
  if(m==='razorpay_qr'||m==='qr')return 'UPI QR (Razorpay)';
  if(m==='upi')return 'UPI'; if(m==='cash')return 'Cash';
  if(m==='bank'||m==='bank_transfer')return 'Bank transfer';
  if(m==='credit'||m==='unpaid'||m==='credit_unpaid'||m==='receivable')return 'Outstanding';
  if(m==='credit_adjust')return 'Credit adjustment';
  if(m==='card')return 'Card'; return m?m.replace(/_/g,' ').toUpperCase():'—'};

function normalize(r){
  r=r||{};
  var orders=(r.orders&&r.orders.length?r.orders:[{id:r.orderId,date:r.orderDate,jarType:r.jarType,qty:r.qty,handling:r.handling,amount:num(r.orderAmount)+num(r.depositAmount)||num(r.amount)+num(r.creditAmount),credit:num(r.creditAmount),paid:num(r.amount)}])
    .map(function(o){return{id:o.id,date:o.date||'',desc:o.desc||'',jarType:o.jarType||o.jar_type||'',qty:o.qty!=null?o.qty:(o.quantity!=null?o.quantity:''),handling:num(o.handling!=null?o.handling:o.handling_charge),amount:num(o.amount),credit:num(o.credit),paid:num(o.paid)}});
  var total=r.total!=null?num(r.total):orders.reduce(function(n,o){return n+o.amount},0);
  var credit=r.credit!=null?num(r.credit):(r.creditAmount!=null?num(r.creditAmount):orders.reduce(function(n,o){return n+o.credit},0));
  var payable=r.payable!=null?num(r.payable):Math.max(0,total-credit);
  var paid=r.paid!=null?num(r.paid):num(r.amount);
  var balance=r.balance!=null?num(r.balance):Math.max(0,payable-paid);
  return{title:r.title||'Payment Receipt',receiptNo:r.receiptNo!=null?r.receiptNo:(r.paymentId!=null?r.paymentId:'—'),
    date:r.date||new Date().toLocaleString('en-IN'),customer:r.customer||'Customer',mobile:r.mobile||'—',
    mode:modeLabel(r.mode),reference:r.reference||'—',receivedBy:r.receivedBy||r.received_by_name||r.received_by||'Team Aquanic',orders:orders,total:total,credit:credit,
    payable:payable,paid:paid,balance:balance,
    balanceBefore:r.balanceBefore,balanceAfter:r.balanceAfter,note:r.note||'',dueBill:!!r.dueBill};
}

function html(r,action){
  var d=normalize(r);
  var rows=d.orders.map(function(o){
    return '<tr><td class="nowrap">'+esc(o.date||'—')+'</td>'
      +'<td><b>'+(o.id==null?'—':'#'+esc(o.id))+'</b>'
      +(o.desc?'<div class="muted">'+esc(o.desc)+'</div>':'')+'</td>'
      +'<td>'+esc(o.jarType||'—')+'</td>'
      +'<td class="c">'+esc(o.qty===''||o.qty==null?'—':o.qty)+'</td>'
      +'<td class="n">'+money(o.amount)+'</td>'
      +'<td class="n">'+(o.handling>0?money(o.handling):'—')+'</td>'
      +'<td class="n">'+(o.credit>0?'−'+money(o.credit):'—')+'</td>'
      +'<td class="n"><b>'+money(o.paid)+'</b></td></tr>';
  }).join('');
  var hasHandling=d.orders.some(function(o){return o.handling>0});
  var tot=function(label,val,cls){return '<tr class="'+(cls||'')+'"><td>'+label+'</td><td class="n">'+val+'</td></tr>'};
  var balLabel=function(v){return money(Math.abs(v))+(v>0.009?' outstanding':v<-0.009?' advance':' settled')};
  var waText='Aquanic '+d.title+'\nReceipt: '+d.receiptNo+'\nCustomer: '+d.customer
    +'\nTotal: '+money(d.total)+(d.credit>0?'\nLess credit: −'+money(d.credit):'')
    +'\nTotal payable: '+money(d.payable)+(d.dueBill?'\nPlease pay this due amount. Thank you!':'\nPaid: '+money(d.paid)+' ('+d.mode+')')
    +'\nBalance: '+money(d.balance)+'\nReceived by: '+d.receivedBy+'\nThank you for choosing Aquanic!\n- Team Aquanic';
  var waNum=String(d.mobile||'').replace(/\D/g,'');
  if(waNum.length===10)waNum='91'+waNum;
  var waUrl='https://wa.me/'+waNum+'?text='+encodeURIComponent(waText);
  return '<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">'
  +'<title>Aquanic '+esc(d.title)+'</title>'
  +'<script src="https://cdnjs.cloudflare.com/ajax/libs/html2pdf.js/0.10.1/html2pdf.bundle.min.js" crossorigin="anonymous" referrerpolicy="no-referrer"><\/script>'
  +'<style>@page{size:A4 portrait;margin:12mm}*{box-sizing:border-box;-webkit-print-color-adjust:exact;print-color-adjust:exact}'
  +'body{font:14px Arial,sans-serif;margin:0;padding:22px;background:#eef3fb;color:#17233d}'
  +'.receipt{width:100%;max-width:760px;margin:auto;background:#fff;border:1px solid #dbe2ee;border-radius:12px;padding:26px}'
  +'.head{display:flex;justify-content:space-between;gap:16px;border-bottom:3px solid #2554e8;padding-bottom:14px}'
  +'.brand{font-size:26px;font-weight:900;color:#173db8;letter-spacing:.5px}.muted{color:#66738a;font-size:12px}'
  +'.title{text-align:right}.title b{font-size:17px;color:#173db8;text-transform:uppercase}'
  +'.info{display:grid;grid-template-columns:1fr 1fr;gap:6px 20px;margin:16px 0;font-size:13.5px;background:#f8fafc;border:1px solid #cbd5e1;border-radius:10px;padding:12px 14px}'
  +'.info span{color:#66738a}.info b{float:right;text-align:right;max-width:62%;overflow-wrap:anywhere}'
  +'table{width:100%;border-collapse:collapse;font-size:13.5px}thead{display:table-header-group}tr{break-inside:avoid;page-break-inside:avoid}'
  +'th{background:#e8eef8;border:1px solid #94a3b8;padding:8px;text-align:left;font-size:11px;text-transform:uppercase}'
  +'td{border:1px solid #cbd5e1;padding:8px;vertical-align:top}.nowrap{white-space:nowrap}.n{text-align:right;white-space:nowrap;font-variant-numeric:tabular-nums}.c{text-align:center}'
  +'.totals{width:min(340px,100%);margin:14px 0 0 auto}.totals td{border:0;padding:6px 8px;font-weight:700}'
  +'.totals tr.pay td{border-top:2px solid #2554e8;font-size:16px;color:#173db8}'
  +'.totals tr.paid td{color:#047857;font-size:16px}.totals tr.bal td{border-top:1px dashed #94a3b8}'
  +'.foot{text-align:center;border-top:1px solid #cbd5e1;margin-top:22px;padding-top:12px;font-size:12px;color:#475569}'
  +'.actions{text-align:center;margin:16px;display:flex;gap:10px;justify-content:center;flex-wrap:wrap}'
  +'.actions button,.actions a{background:#2554e8;color:#fff;border:0;border-radius:12px;padding:16px 24px;min-height:56px;font:800 16px Arial,sans-serif;cursor:pointer;text-decoration:none;display:inline-flex;align-items:center}'
  +'.actions .wa{background:#128c4a}.actions .ghost{background:#fff;color:#2554e8;border:1.5px solid #2554e8}'
  +'@media print{body{background:#fff;padding:0}.receipt{border:0;padding:4px;max-width:none}.no-print{display:none!important}}'
  +'@media(max-width:520px){body{padding:8px}.receipt{padding:12px}.info{grid-template-columns:1fr}table{font-size:11.5px}th,td{padding:5px 4px}th{font-size:9.5px}}'
  +'</style></head><body><main class="receipt" id="receiptDoc">'
  +'<div class="head"><div><img src="assets/aquanic-logo.svg" alt="Aquanic" width="175" height="56" style="width:175px;height:56px;display:block" onerror="this.outerHTML=\'<div class=&quot;brand&quot;>AQUANIC</div>\'"><div class="muted">Freshness in Every Drop.</div></div>'
  +'<div class="title"><b>'+esc(d.title)+'</b><div class="muted">Receipt no. '+esc(d.receiptNo)+'</div><div class="muted">'+esc(d.date)+'</div></div></div>'
  +'<div class="info"><div><span>Customer</span><b>'+esc(d.customer)+'</b></div><div><span>Mobile</span><b>'+esc(d.mobile)+'</b></div>'
  +'<div><span>Payment type</span><b>'+esc(d.mode)+'</b></div><div><span>Reference</span><b>'+esc(d.reference)+'</b></div>'
  +(d.dueBill?'':'<div><span>Received by</span><b>'+esc(d.receivedBy)+'</b></div>')+'</div>'
  +'<table><thead><tr><th>Date</th><th>Order</th><th>Jar type</th><th class="c">Qty</th><th class="n">Amount</th><th class="n">Handling</th><th class="n">Credit</th><th class="n">Paid</th></tr></thead><tbody>'+rows+'</tbody></table>'
  +(hasHandling?'<div class="muted" style="margin-top:6px">Handling charges are included in the Amount.</div>':'')
  +'<table class="totals">'
  +tot('Total',money(d.total))
  +(d.credit>0?tot('Less credit','−'+money(d.credit)):'')
  +tot('Total payable',money(d.payable),'pay')
  +tot('Paid',money(d.paid),'paid')
  +tot('Balance',money(d.balance),'bal')
  +(d.balanceBefore!=null&&d.balanceAfter!=null
    ?tot('Account balance before',balLabel(num(d.balanceBefore)))+tot('Account balance after',balLabel(num(d.balanceAfter))):'')
  +'</table>'
  +(d.note?'<div class="muted" style="margin-top:12px">'+esc(d.note)+'</div>':'')
  +'<div class="foot"><b>Aquanic · Freshness in Every Drop.</b><br>'+(d.dueBill?'This is a due bill — payment not yet received. Please pay <b>'+money(d.balance)+'</b>. Thank you for choosing Aquanic!':'Payment received by <b>'+esc(d.receivedBy)+'</b>. Thank you for choosing Aquanic!')+'<br><b>- Team Aquanic</b></div></main>'
  + '<div class="actions no-print"><button onclick="downloadPdf()">⬇ Download PDF</button>'
  +'<button class="wa" onclick="sharePdf()">Share PDF on WhatsApp</button>'
  +(waNum?'<a class="ghost" target="_blank" rel="noopener" href="'+esc(waUrl)+'">WhatsApp message</a>':'')
  +'<button class="ghost" onclick="window.print()">Print</button></div>'
  +'<script>var FNAME='+JSON.stringify((d.dueBill?'Aquanic-Due-Bill-':'Aquanic-Receipt-')+String(d.receiptNo).replace(/[^a-z0-9]+/gi,'-')+'.pdf')+';'
  +'function makePdf(){return window.html2pdf().set({margin:[10,10,10,10],filename:FNAME,image:{type:"jpeg",quality:0.98},'
  +'html2canvas:{scale:2,useCORS:true,backgroundColor:"#ffffff",logging:false},jsPDF:{unit:"mm",format:"a4",orientation:"portrait"},'
  +'pagebreak:{mode:["css","legacy"],avoid:["tr"]}}).from(document.getElementById("receiptDoc"))}'
  +'function downloadPdf(){if(typeof window.html2pdf!=="function"){window.print();return}makePdf().save()}'
  +'async function sharePdf(){try{if(typeof window.html2pdf!=="function")throw 0;'
  +'var blob=await makePdf().outputPdf("blob");var file=new File([blob],FNAME,{type:"application/pdf"});'
  +'if(navigator.canShare&&navigator.canShare({files:[file]})){await navigator.share({files:[file],title:"Aquanic Receipt"});return}'
  +'throw 0}catch(e){downloadPdf();alert("PDF downloaded — attach it in WhatsApp to send to the customer.")}}'
  +'var ACT='+JSON.stringify(action||'')+';window.addEventListener("load",function(){setTimeout(function(){if(ACT==="download")downloadPdf();else if(ACT==="print")window.print();else if(ACT==="whatsapp")sharePdf()},450)});'
  +'<\/script></body></html>';
}

function fname(r){var d=normalize(r);return (d.dueBill?'Aquanic-Due-Bill-':'Aquanic-Receipt-')+String(d.receiptNo).replace(/[^a-z0-9]+/gi,'-')+'.pdf'}
function saveBlob(blob,name){
  var url=URL.createObjectURL(blob);
  var a=document.createElement('a');
  a.href=url;a.download=name;a.rel='noopener';a.style.display='none';
  document.body.appendChild(a);a.click();a.remove();
  setTimeout(function(){URL.revokeObjectURL(url)},4000);
  return true;
}
var pdfLibPromise=null;
function ensurePdfLib(){
  if(typeof window.html2pdf==='function')return Promise.resolve();
  if(pdfLibPromise)return pdfLibPromise;
  pdfLibPromise=new Promise(function(resolve,reject){
    var s=document.createElement('script');
    s.src='https://cdnjs.cloudflare.com/ajax/libs/html2pdf.js/0.10.1/html2pdf.bundle.min.js';
    s.crossOrigin='anonymous';s.referrerPolicy='no-referrer';
    s.onload=function(){if(typeof window.html2pdf==='function')resolve();else reject(new Error('PDF library loaded but html2pdf is unavailable'))};
    s.onerror=function(){reject(new Error('Could not load the PDF library. Check network/ad-blocker settings.'))};
    document.head.appendChild(s);
  }).catch(function(e){pdfLibPromise=null;throw e});
  return pdfLibPromise;
}
function pdfBlob(r){
  return ensurePdfLib().then(function(){
    var parsed=new DOMParser().parseFromString(html(r,''),'text/html');
    var source=parsed.getElementById('receiptDoc');
    if(!source)throw new Error('Receipt content could not be prepared');
    var host=document.createElement('div');
    host.setAttribute('aria-hidden','true');
    host.style.cssText='position:fixed;left:-10000px;top:0;width:760px;background:#fff;z-index:-1;pointer-events:none';
    var styles=parsed.querySelectorAll('style');
    styles.forEach(function(st){host.appendChild(st.cloneNode(true))});
    var node=source.cloneNode(true);
    host.appendChild(node);document.body.appendChild(host);
    return window.html2pdf().set({margin:[10,10,10,10],filename:fname(r),
      image:{type:'jpeg',quality:0.98},
      html2canvas:{scale:2,useCORS:true,backgroundColor:'#ffffff',logging:false},
      jsPDF:{unit:'mm',format:'a4',orientation:'portrait'},
      pagebreak:{mode:['css','legacy'],avoid:['tr']}})
      .from(node).outputPdf('blob').then(function(blob){host.remove();return blob;},function(e){host.remove();throw e});
  });
}
function download(r){
  pdfBlob(r).then(function(blob){saveBlob(blob,fname(r));})
  .catch(function(e){
    console.warn('Receipt PDF download failed, saving HTML copy:',e);
    saveBlob(new Blob([html(r,'')],{type:'text/html'}),fname(r).replace(/\.pdf$/,'.html'));
  });
  return true;
}
function share(r){
  pdfBlob(r).then(function(blob){
    var file=new File([blob],fname(r),{type:'application/pdf'});
    if(navigator.canShare&&navigator.canShare({files:[file]})){
      return navigator.share({files:[file],title:'Aquanic Receipt'});
    }
    saveBlob(blob,fname(r));
    var d=normalize(r),num=String(d.mobile||'').replace(/\D/g,'');
    if(num.length===10)num='91'+num;
    if(num)window.open('https://wa.me/'+num+'?text='+encodeURIComponent('Aquanic '+d.title+' PDF downloaded — attaching it here.\n- Team Aquanic'),'_blank');
  }).catch(function(e){console.warn('Receipt share failed:',e);download(r);});
  return true;
}
function printReceipt(r,existingWindow){
  if(existingWindow&&!existingWindow.closed){
    existingWindow.document.open();existingWindow.document.write(html(r,'print'));existingWindow.document.close();
    return true;
  }
  renderFrame(r).then(function(f){
    try{f.contentWindow.focus();f.contentWindow.print();}catch(e){console.warn(e)}
    setTimeout(function(){f.remove()},60000);
  }).catch(function(e){console.warn('Receipt print failed:',e);download(r);});
  return true;
}
function open(r,existingWindow,action){
  if(action==='download')return download(r);
  if(action==='whatsapp')return share(r);
  if(action==='print')return printReceipt(r,existingWindow);
  if(existingWindow&&!existingWindow.closed){
    existingWindow.document.open();existingWindow.document.write(html(r,action));existingWindow.document.close();
    return true;
  }
  return download(r);
}
window.AquanicReceipt={html:html,open:open,download:download,share:share,print:printReceipt,normalize:normalize};
})();
