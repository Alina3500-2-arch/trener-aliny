/* Only aggregate counts go into the local cache. No changes to the editorial calendar. */
window.PublicationCheck=(()=>{
 const key='calendar-read-v1', cache='calendar-counts-v1';
 let busy=false, error='', report=read();
 function read(){try{return JSON.parse(localStorage.getItem(cache)||'null')}catch{return null}}
 function summary(rule,date){
  const prefix='repeat:publish-',id=rule.historyId||rule.id;
  if(!id.startsWith(prefix)||!report||!localStorage.getItem(key))return null;
  const row=report.days[date]?.[id.slice(prefix.length)];
  const time=id==='repeat:publish-dashu'&&date>='2026-12-14'
   ? (rule.id===id&&(!rule.time||rule.time==='13:00')?'16:00':rule.time)
   : row?.time||rule.time;
  if(row?.ok>0&&row.ok===row.total)return {done:true,note:'Подтверждено '+row.ok+'/'+row.total,time};
  if(error||Date.now()-report.at>180000)return {manual:!row,note:'Нет свежих данных',time};
  if(!row)return {manual:true,note:'Нет карточки',time,alert:!!time&&date+' '+time<report.now&&date===report.now.slice(0,10)};
  const late=!!time&&date+' '+time<report.now;
  const note=row.failed?'Ошибка публикации':late?'Нет подтверждения':row.ok?'Частично':'По плану';
  return {time,alert:late||row.failed,note:note+' · '+row.ok+'/'+row.total};
 }
 function notify(){window.dispatchEvent(new Event('publicationchange'))}
 async function refresh(code){
  const token=code||localStorage.getItem(key);
  if(!token||busy||document.hidden&&!code)return;
  busy=true;
  const controller=new AbortController(),timer=setTimeout(()=>controller.abort(),12000);
  try{
   const r=await fetch('https://mamaboss-smm.ru/publication-check.php',{method:'POST',body:token,credentials:'omit',cache:'no-store',signal:controller.signal});
   if(!r.ok)throw Error(r.status===403?'Проверь код':'Нет связи с календарями');
   const data=await r.json();
   if(!data.days||!data.now)throw Error();
   report={...data,at:Date.now()};
   localStorage.setItem(key,token);localStorage.setItem(cache,JSON.stringify(report));error='';
  }catch(e){error=e.message==='Проверь код'?e.message:'Нет связи с календарями'}
  finally{clearTimeout(timer);busy=false;notify()}
 }
 function setup(){
  const panel=document.createElement('div');
  panel.className='pubPanel';
  panel.innerHTML='<span></span><button type="button"></button><button type="button">Отключить</button><form hidden><input aria-label="Код календарей" type="password" placeholder="Код календарей" autocomplete="off" required><button>Готово</button></form>';
  document.getElementById('diary').before(panel);
  const [action,off]=panel.querySelectorAll('button'),form=panel.querySelector('form'),input=panel.querySelector('input');
  function paint(){
   const on=!!localStorage.getItem(key);
   panel.querySelector('span').textContent=error||(on&&report?'Альбина · Q · DASHU · '+report.now.slice(8,10)+'.'+report.now.slice(5,7)+' в '+report.now.slice(-5):'Календари клиентов');
   action.textContent=on?'Обновить':'Подключить';off.hidden=!on;
  }
  action.onclick=()=>{if(localStorage.getItem(key))refresh();else{form.hidden=false;input.focus()}};
  off.onclick=()=>{if(busy)return;localStorage.removeItem(key);localStorage.removeItem(cache);report=null;error='';notify()};
  form.onsubmit=async e=>{e.preventDefault();await refresh(input.value.trim());if(!error){input.value='';form.hidden=true}};
  window.addEventListener('publicationchange',paint);paint();
 }
 window.addEventListener('storage',e=>{if(e.key===cache){report=read();error='';notify()}});
 if(window===window.top){
  const wake=()=>{if(!document.hidden){report=read();refresh()}};
  window.addEventListener('pageshow',wake);
  window.addEventListener('focus',wake);
  if(document.readyState==='loading')document.addEventListener('DOMContentLoaded',wake,{once:true});
  document.addEventListener('visibilitychange',wake);
  setInterval(()=>refresh(),60000);
 }else{
  setInterval(()=>{if(!document.hidden&&(!report||Date.now()-report.at>100000))refresh()},90000)
 }
 return {has:(date,code)=>!!localStorage.getItem(key)&&!!report?.days?.[date]?.[code],summary,setup,pending:()=>busy,readLatest:()=>{report=read()}};
})();
