/* Shared checklist. Personal answers and completion states stay on this device. */
window.DecemberPlan = (function(){
 const id='sales-dec26', key='alina-daily-tasks-v1';
 const rows=[
 ['Исходная точка','Зафиксировать доход и доступное время','Сверить исходные данные'],
 ['Навыки','Назвать 3 задачи, которые легко даются','Собрать список навыков и примеров работ'],
 ['Услуги','Выбрать 2 услуги, которые готова попробовать','Сравнить спрос, цены и затраты времени'],
 ['Блоги','Выбрать 2 близких по стилю автора','Разобрать продажи авторов из России и других стран'],
 ['Цифровые продукты','Отметить приемлемый объём поддержки','Сравнить продукты и приложения по цене и рискам'],
 ['Выбор направлений','Выбрать 2 идеи для обсуждения','Оценить минимум 5 направлений по спросу, сроку, затратам, рискам и комфорту'],
 ['Отдых',null,'Подвести итоги недели и отметить пробелы'],
 ['Личный блог','Выбрать формулировку для профиля','Предложить 3 варианта позиционирования'],
 ['Аудитория','Вспомнить 3 реальных вопроса клиентов','Связать вопросы с потребностями аудитории'],
 ['Рилсы','Выбрать 3 формата для съёмки','Разобрать первые секунды, удержание и пересылки'],
 ['Воронки','Отметить, где теряются обращения','Сравнить путь от просмотра к заявке на доступных примерах'],
 ['Услуги','Уточнить границы работы без лишних правок','Подготовить 2 предложения с результатом и ценой'],
 ['Банк идей','Отобрать 6 тем для старта','Подготовить 50 идей и сгруппировать по темам'],
 ['Отдых',null,'Подвести итоги и сверить нагрузку'],
 ['Профиль','Выбрать фото и описание','Подготовить оформление и описание профиля'],
 ['Сценарии','Прочитать вслух и отметить неудобные фразы','Написать 6 сценариев с планами кадров'],
 ['Январь','Согласовать 1 эксперимент и расписание','Определить показатели, срок и план на 3 рилса в неделю'],
 ['Отдых',null,null]
 ];
 const tasks=rows.flatMap(([topic,mine,helper],i)=>[mine,helper].flatMap((title,j)=>title?[{
 id:id+'-'+i+'-'+j, title,topic,owner:j?'Codex':'Алина',due:'2026-12-'+(14+i),done:i===0,limit:j?30:15,spent:0
 }]:[]));
 function init(){
 const days=JSON.parse(localStorage.getItem(key)||'{}');
 if(!days._publicationSchedule){
 const rules=days.$series ||= {};
 const all=[1,2,3,4,5,6,0];
 for(const [code,title,time,weekdays,minutes] of [
 ['slotsAM','Q клиника · Окошки утром','09:00',[1],5],
 ['reel','Q клиника · Рилс','11:00',all,10],
 ['story','Q клиника · Сторис','11:30',all,10],
 ['slots','Q клиника · Окошки','18:00',all,5],
 ['dashu','DASHU · 1 рилс','',[1,2,3,4,5,6],10]
 ]){
 const rid='repeat:publish-'+code;
 const norm=x=>String(x).toLowerCase().replace(/[^а-яa-z0-9]/g,'');
 const existing=Object.values(rules).find(r=>norm(r.title)===norm(title)&&(!r.until||r.until>'2026-12-14'));
 if(existing){existing.minutes ||= minutes;continue}
 rules[rid]={id:rid,title,time,weekdays,minutes,from:'2026-12-14',done:{},link:''};
 }
 days._publicationSchedule=true;
 localStorage.setItem(key,JSON.stringify(days));
 }
 if(!days._dec26){
 for(const t of tasks.filter(x=>x.owner==='Алина')){
 const list=days[t.due]||=[];
 if(!list.some(x=>x.id===t.id)) list.push({id:t.id,title:t.title,done:t.done,link:'project:'+id,time:''});
 }
 days._dec26=true;localStorage.setItem(key,JSON.stringify(days));
 }
 }
 const finished=['sales-dec26-1-1','sales-dec26-1-0','sales-dec26-2-1','sales-dec26-3-1','sales-dec26-3-0','sales-dec26-4-1','sales-dec26-5-1','sales-dec26-6-1','sales-dec26-7-1','sales-dec26-8-1','sales-dec26-9-1','sales-dec26-9-0','sales-dec26-10-1','sales-dec26-10-0','sales-dec26-11-1','sales-dec26-12-1','sales-dec26-12-0','sales-dec26-13-1','sales-dec26-14-1','sales-dec26-15-1','sales-dec26-15-0'];
 function update(p){
 if(!p)return;
 p.applied ||= [];
 for(const taskId of finished){
 const t=p.tasks.find(x=>x.id===taskId);
 if(t&&!p.applied.includes(taskId)){t.done=true;sync(p,taskId);p.applied.push(taskId)}
 }
 }
 function edit(t,remove){
 if(t?.owner!=='Алина')return;
 const days=JSON.parse(localStorage.getItem(key)||'{}');
 const day=Object.keys(days).find(k=>Array.isArray(days[k])&&days[k].some(d=>d.id===t.id));
 if(!day)return;
 const d=days[day].find(d=>d.id===t.id);
 d.title=t.title;
 if(remove||day!==t.due){
 days[day]=days[day].filter(x=>x!==d);
 if(!remove)(days[t.due||day]||=[]).push(d);
 }
 localStorage.setItem(key,JSON.stringify(days));
 }
 function sync(p,write){
 if(!p)return;
 const days=JSON.parse(localStorage.getItem(key)||'{}');
 for(const t of p.tasks.filter(x=>x.owner==='Алина')){
 const d=days[t.due]?.find(x=>x.id===t.id);
 if(!d)continue;
 if(write===t.id){d.done=t.done;if(t.done)d.doneDate=t.due;else delete d.doneDate;localStorage.setItem(key,JSON.stringify(days))}
 else {t.done=d.done;t.title=d.title;}
 }
 }
 init();
 return {id,tasks,sync,edit,update};
})();
