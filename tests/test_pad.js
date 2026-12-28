// Run from the project root with node --test tests/test_pad.js.
const test = require('node:test');
const assert = require('node:assert/strict');
const vm = require('node:vm');
const fs = require('node:fs');

function setup(signedIn=true, visualViewport, stallFirst=false, WebSocket, performance, stored={acceleration:'off'}, reply={}) {
  const elements = {}, requests = [], bodies = [], listeners = {};
  const get = id => elements[id] ??= {children:[],addEventListener:(name,fn)=>{listeners[name]=fn;}, style:{}, dataset:{}, getBoundingClientRect:()=>({left:0,top:0}), setPointerCapture() {}, setSelectionRange() {}, setAttribute() {}, focus() {}, querySelectorAll:()=>[]};
  get('digits').children = Array.from({length:6},()=>({
    dataset:{}, textContent:'', replaceChildren(){this.textContent='';},
    append(node){this.textContent=node.textContent; this.glyph=node;}
  }));
  get("pair").requestSubmit = () => get("pair").onsubmit({preventDefault(){}});
  const source = fs.readFileSync('remote.js', 'utf8');
  const button = {dataset:{c:'click'}};
  const document = {documentElement:{},createElement:()=>({}),getElementById:get, querySelectorAll:q=>q.startsWith('body') ? [] : [button],
    addEventListener:(name, fn) => {listeners[name] = fn;}};
  vm.runInNewContext(source, {
    document, crypto:require('node:crypto').webcrypto, window:{performance,WebSocket,location:{host:"test.local:8765"},visualViewport,addEventListener:(name,fn)=>{listeners[name]=fn;},scrollTo() {}}, localStorage:{getItem:key=>stored[key] ?? null,setItem(key,value){stored[key]=value;}}, sessionStorage:{getItem:()=>signedIn,setItem(){},removeItem(){}},
    setInterval(fn,ms) {if(ms===17)listeners.frame=fn;}, clearInterval() {}, setTimeout, clearTimeout, AbortController,
    fetch:async (_, options) => {
      bodies.push(JSON.parse(options.body)); requests.push(bodies.at(-1).cmd);
      if (stallFirst && requests.length === 1) {
        return new Promise((_,reject) => options.signal.addEventListener('abort',()=>reject(options.signal.reason)));
      }
      return {ok:true, json:async () => ({token:true, computerName:"Тестовый Mac", ...reply})};
    }
  });
  return {pad:get('pad'), button, requests, document, listeners, bodies, get};
}
const touch = (x, id=1) => ({isPrimary:id===1, pointerId:id, clientX:x, clientY:0});
test('movement is sent before click', async () => {
  const {pad, button, requests} = setup();
  pad.onpointerdown(touch(0));
  pad.onpointerup(touch(100));
  button.onclick();
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(requests, ['move','move','click']);
});
test('two fingers produce only one right click', () => {
  const {pad, requests} = setup();
  pad.onpointerdown(touch(0));
  pad.onpointerdown(touch(0,2));
  pad.onpointerup(touch(0,2));
  pad.onpointerup(touch(0));
  assert.deepEqual(requests, ['right']);
});
test('hiding page discards queued clicks', async () => {
  const {button, requests, document, listeners} = setup();
  button.onclick();
  button.onclick();
  document.hidden = true;
  listeners.visibilitychange();
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(requests, ['click']);
});
test('every keyboard and media button sends its own command', async () => {
  const commands = [...fs.readFileSync('index.html','utf8').matchAll(/data-c="([^"]+)"/g)]
    .map(match => match[1]).filter(cmd => !['click','right'].includes(cmd));
  assert.deepEqual(commands.sort(), ['back','down','esc','forward','full','mute','play','up']);
  for (const cmd of commands) {
    const {button, requests} = setup();
    button.dataset.c = cmd;
    button.onclick();
    await new Promise(resolve => setImmediate(resolve));
    assert.deepEqual(requests, [cmd]);
  }
});
const tick = () => new Promise(resolve => setImmediate(resolve));
const finger = (id,x,y=0) => ({pointerId:id, clientX:x, clientY:y});
function tap(pad) { pad.onpointerdown(touch(10)); pad.onpointerup(touch(10)); }
test('buttons below pad dispatch distinct left and right clicks', async () => {
  const html = fs.readFileSync('index.html','utf8').split('id="pad"')[1];
  assert.deepEqual([...html.matchAll(/data-c="([^"]+)"/g)].map(m=>m[1]),['click','right']);
  const {button, requests} = setup();
  button.onclick(); button.dataset.c='right'; button.onclick();
  await tick();
  assert.deepEqual(requests,['click','right']);
});
test('second quick tap completes double click', async () => {
  const {pad,requests} = setup();
  tap(pad); tap(pad); await tick();
  assert.deepEqual(requests,['click','secondClick']);
});
test('drag ends on release or cancellation', async () => {
  for (const end of ['onpointerup','onpointercancel','onlostpointercapture']) {
    const {pad,requests} = setup();
    tap(pad); await tick();
    pad.onpointerdown(touch(10)); pad.onpointermove(touch(24)); await tick();
    pad[end](touch(24)); await tick();
    assert.equal(requests[1],'dragStart');
    assert.equal(requests.at(-1),'dragEnd');
    if (end === 'onpointerup') assert.equal(requests[2],'drag');
  }
});
test('two axes scroll with no stray movement after finger lifts', () => {
  const {pad,requests,bodies} = setup();
  pad.onpointerdown(finger(1,10)); pad.onpointerdown(finger(2,70));
  pad.onpointermove(finger(1,18,14)); pad.onpointermove(finger(2,78,14));
  pad.onpointerup(finger(1,18,14)); pad.onpointerup(finger(2,120,14));
  assert.deepEqual(requests,['scroll']);
  assert.deepEqual([bodies[0].x,bodies[0].y],[12,21]);
});
test('pinch locks zoom without scroll', () => {
  for (const direction of [1,-1]) {
    const {pad,requests} = setup();
    pad.onpointerdown(touch(30)); pad.onpointerdown(touch(100,2));
    pad.onpointermove(touch(30-direction*18)); pad.onpointermove(touch(100+direction*18,2));
    pad.onpointerup(touch(30-direction*18)); pad.onpointerup(touch(100+direction*18,2));
    assert.deepEqual(requests,[direction>0?'zoomIn':'zoomOut']);
  }
});
test('one desktop switch per swipe', () => {
  const {pad,requests} = setup();
  for (let i=1;i<=3;i++) pad.onpointerdown(touch(100+i*10,i));
  for (let i=1;i<=3;i++) pad.onpointermove(touch(20+i*10,i));
  for (let i=1;i<=3;i++) pad.onpointerup(touch(20+i*10,i));
  assert.deepEqual(requests,['spaceRight']);
});
test('speed slider adjusts cursor delta', () => {
  const {get,pad,bodies} = setup();
  get('speed').value='1.5'; get('speed').oninput();
  pad.onpointerdown(touch(0)); pad.onpointerup(touch(20));
  assert.equal(bodies[0].x,60);
});
test('fast parallel horizontal motion is not a pinch', () => {
  const {pad,requests} = setup();
  pad.onpointerdown(touch(10)); pad.onpointerdown(touch(90,2));
  pad.onpointermove(touch(45)); pad.onpointermove(touch(125,2));
  pad.onpointerup(touch(45)); pad.onpointerup(touch(125,2));
  assert.deepEqual(requests,['scroll']);
});
test('three fingers switch desktops horizontally and show windows vertically', () => {
  for (const [x,y,cmd] of [[-45,0,'spaceRight'],[45,0,'spaceLeft'],[0,-45,'mission'],[0,45,'windows'],[15,10,null],[45,45,null]]) {
    const {pad,requests} = setup();
    for(let i=1;i<=3;i++) pad.onpointerdown(finger(i,40*i,70));
    for(let i=1;i<=3;i++) pad.onpointermove(finger(i,40*i+x,70+y));
    for(let i=1;i<=3;i++) pad.onpointerup(finger(i,40*i+x,70+y));
    assert.deepEqual(requests,cmd ? [cmd] : []);
  }
});
test('keyboard mirrors Unicode immediately without duplicate delivery', async () => {
  const {get,bodies} = setup();
  get('openKeys').onclick();
  assert.equal(get('keyboard').hidden,false);
  const text = 'Тест Hello 123! 🙂';
  get('draft').value = text;
  get('draft').oninput({});
  get('draft').oninput({});
  await tick();
  assert.equal(bodies.length,1);
  assert.equal(bodies[0].text,text);
  assert.match(bodies[0].id,/^[a-f0-9]{24}$/);
  assert.equal(get('draft').value,text);
});
test('modifiers only apply to the next key and reset when hidden', async () => {
  const {get,bodies,document,listeners} = setup();
  const press = dataset => get('keypad').onclick({target:{closest:()=>({dataset,setAttribute(){}})}});
  get('openKeys').onclick();
  press({mod:'1'}); press({mod:'8'}); press({key:'z'}); press({key:'return'});
  await tick();
  assert.deepEqual(bodies.map(b=>b.mods),[9,0]);
  press({mod:'2'});
  document.hidden=true; listeners.visibilitychange();
  assert.equal(get('keyboard').hidden,true);
  document.hidden=false; get('openKeys').onclick(); press({key:'left'});
  assert.equal(bodies[2].mods,0);
  get('closeKeys').onclick();
  assert.equal(get('remote').hidden,false);
});
test('live input respects IME, repeated letters, deletion and Enter', async () => {
  const {get,bodies} = setup();
  get('openKeys').onclick();
  const field = get('draft');
  field.oncompositionstart();
  field.value += 'я';
  field.oninput({isComposing:true});
  assert.equal(bodies.length,0);
  field.oncompositionend();
  field.oninput({});
  for (const c of ['я',' ','🙂']) { field.value += c; field.oninput({}); }
  field.value = 'яя '; field.oninput({});
  field.value += '\n'; field.oninput({});
  await tick();
  assert.equal(bodies.map(b=>b.text||'').join(''),'яя 🙂');
  assert.deepEqual(bodies.slice(-2).map(b=>b.key),['backspace','return']);
});
const later = ms => new Promise(resolve => setTimeout(resolve,ms));
test('the field empties only when the Mac shows that Enter sent the text', async () => {
  for (const [length,left] of [[0,''],[6,'привет\n'],[null,'привет\n']]) {
    for (const panel of [false,true]) {
      const {get,bodies} = setup(true,undefined,false,undefined,undefined,{acceleration:'off'},{length});
      get('openKeys').onclick();
      const field = get('draft');
      field.value = 'привет'; field.oninput({});
      if (panel) get('keypad').onclick({target:{closest:()=>({dataset:{key:'return'}})}});
      else { field.value += '\n'; field.oninput({}); }
      await tick();
      assert.equal(field.value,'привет\n');
      await later(300);
      assert.ok(bodies.some(b=>b.cmd === 'field'));
      assert.equal(field.value,left);
      get('closeKeys').onclick();
    }
  }
});
test('text typed right after sending stays', async () => {
  const {get} = setup(true,undefined,false,undefined,undefined,{acceleration:'off'},{length:2});
  get('openKeys').onclick();
  const field = get('draft');
  field.value = 'привет'; field.oninput({});
  field.value += '\n'; field.oninput({});
  field.value += 'да'; field.oninput({});
  await later(300);
  assert.equal(field.value,'да');
});
test('Clear touches only the phone', async () => {
  const {get,bodies} = setup();
  get('openKeys').onclick();
  get('draft').value = 'текст'; get('draft').oninput({});
  await tick();
  get('clear').onclick();
  await tick();
  assert.equal(get('draft').value,'');
  assert.equal(bodies.length,1);
});
test('a long selection is deleted at once', async () => {
  const {get,bodies} = setup();
  get('openKeys').onclick();
  const field = get('draft');
  for (const length of [200,300]) {
    while (field.value.length < length) { field.value += 'я'.repeat(100); field.oninput({}); await tick(); }
    bodies.length = 0;
    field.value = ''; field.oninput({});
    await tick();
    assert.equal(field.value,'');
    assert.deepEqual(bodies.map(b=>[b.cmd,b.key,b.count]),length === 200 ? [['repeat','backspace',200]] :
      [['repeat','backspace',256],['repeat','backspace',44]]);
  }
});
test('the phone keyboard waits for a tap', () => {
  const {get} = setup();
  let focused = false;
  get('draft').focus = () => { focused = true; };
  get('openKeys').onclick();
  assert.equal(focused,false);
});
test('Cmd Shift P from iOS keyboard applies only once', async () => {
  const {get,bodies} = setup();
  get('openKeys').onclick();
  for (const mod of ['8','1']) get('keypad').onclick({target:{closest:()=>({dataset:{mod},setAttribute(){}})}});
  for (const c of ['P','p']) { get('draft').value += c; get('draft').oninput({}); }
  await tick();
  assert.equal(bodies[0].key,'p');
  assert.equal(bodies[0].mods,9);
  assert.equal(bodies[1].text,'p');
});
test('editing the middle of the mirror sends only the change', async () => {
  const {get,bodies} = setup();
  get('openKeys').onclick();
  const field = get('draft');
  field.value = 'мир'; field.selectionStart=3; field.oninput({});
  await tick();
  field.value = 'мор'; field.selectionStart=2; field.oninput({});
  await tick();
  assert.deepEqual(bodies.map(b=>b.text||b.key),['мир','left','backspace','о']);
  assert.equal(field.value,'мор');
});
test('keyboard row precedes pad, no manual submit or mode switch', () => {
  const html = fs.readFileSync('index.html','utf8');
  assert.match(html, /class="screen">.*data-c="full".*data-c="esc">Esc<.*id="openKeys".*<\/div>/);
  assert.ok(html.indexOf('id="openKeys"') < html.indexOf('id="pad"'));
  assert.doesNotMatch(html, /id="live"|sendText|Отправить/);
});
test('external trackpad scroll batches and keeps both axes', () => {
  const {listeners,bodies}=setup();
  let stopped=0;
  for(let i=0;i<2;i++) listeners.wheel({deltaX:3,deltaY:-12,deltaMode:0,preventDefault(){stopped++;}});
  listeners.frame();
  assert.equal(stopped,2);
  assert.deepEqual(bodies.map(b=>[b.cmd,b.x,b.y]),[['scroll',-6,24]]);
});
test('secondary mouse click cannot produce a left tap', () => {
  const {pad,requests}=setup();
  const event={...touch(10),pointerType:'mouse',button:2,preventDefault(){}};
  pad.onpointerdown(event); pad.onpointerup(event);
  assert.deepEqual(requests,['right']);
});
test('resizing the iPad window during a drag releases the mouse', async () => {
  const {pad,requests,listeners}=setup();
  tap(pad); await tick();
  pad.onpointerdown(touch(10)); pad.onpointermove(touch(42)); await tick();
  listeners.resize(); pad.onpointerup(touch(42)); await tick();
  assert.deepEqual(requests,['click','dragStart','dragEnd']);
});
test('PIN caret follows digits, paste and erase; unchanged digits keep their glyph', () => {
  const {get} = setup();
  const pin = get('pin'), slots = get('digits').children;
  const position = () => slots.findIndex(slot => slot.dataset.current === 'true');
  pin.onfocus();
  assert.equal(position(),0);
  pin.value = '2'; pin.oninput();
  const first = slots[0].glyph;
  pin.value = '2a3'; pin.oninput();
  assert.equal(position(),2);
  assert.equal(slots[0].glyph,first);
  pin.value = '2'; pin.oninput();
  assert.equal(position(),1);
  pin.onpaste({preventDefault(){},clipboardData:{getData:()=> '12 34-56'}});
  assert.equal(position(),-1);
  assert.equal(slots.map(s=>s.textContent).join(''),'123456');
});
test('successful pairing displays the host name and clears all PIN glyphs',async () => {
  const {get} = setup();
  get('pin').value='123456'; get('pin').oninput();
  await get('pair').onsubmit({preventDefault(){}});
  assert.equal(get('linkState').textContent,'Тестовый Mac');
  assert.equal(get('deviceName').textContent,'Тестовый Mac');
  assert.equal(get('pin').value,'');
  assert.ok(get('digits').children.every(s=>!s.textContent));
});
test('Fn applies once and combines with Shift',async () => {
  const {get,bodies}=setup();
  get('openKeys').onclick();
  const press = dataset => get('keypad').onclick({target:{closest:()=>({dataset,setAttribute(){}})}});
  press({mod:'16'}); press({mod:'1'}); press({key:'left'}); press({key:'right'});
  await tick();
  assert.deepEqual(bodies.map(b=>b.mods),[17,0]);
});
test('typing or pasting six digits submits exactly once without a button', async () => {
  for (const paste of [true,false]) {
    const {get,bodies}=setup(false);
    const pin=get('pin');
    if (paste) pin.onpaste({preventDefault(){},clipboardData:{getData:()=> '12 34 56'}});
    else for(const n of '123456') { pin.value += n; pin.oninput(); }
    assert.equal(bodies.length,0);
    await new Promise(resolve=>setTimeout(resolve,300));
    assert.deepEqual(bodies,[{pin:'123456'}]);
    assert.equal(get('remote').hidden,false);
  }
});
test('deleting the last digit cancels automatic pairing', async () => {
  const {get,bodies}=setup(false);
  get('pin').value='123456'; get('pin').oninput();
  get('pin').value='12345'; get('pin').oninput();
  await new Promise(resolve=>setTimeout(resolve,300));
  assert.equal(bodies.length,0);
});

test('language defaults to Russian and switches pairing instructions', () => {
  const {document,get} = setup(false);
  assert.equal(document.documentElement.lang, 'ru');
  for (const lang of ['en','ru']) {
    get('language').value = lang;
    get('language').onchange();
    assert.equal(document.documentElement.lang, lang);
    assert.match(get('prompt').textContent, lang === 'en' ? /Enter/ : /Введите/);
  }
});

test('PIN follows the visible Safari viewport when the keyboard opens', () => {
  const events = {};
  const view = {height:410,offsetTop:10,addEventListener(type,fn){events[type]=fn;}};
  const {get} = setup(false,view);
  const login = get('login');
  login.style.setProperty = (key,value) => {login.style[key]=value;};
  get('pin').onfocus();
  assert.equal(login.dataset.compact,'regular');
  view.height = 160;
  events.resize();
  assert.equal(login.dataset.compact,'small');
  assert.equal(login.style['--visible-height'],'160px');
  view.offsetTop = 90;
  events.scroll();
  assert.equal(login.style['--visible-top'],'90px');
  get('pin').onblur();
  events.resize();
  assert.equal(login.dataset.compact,undefined);
});

test('network loss discards queued clicks and reconnect checks the session', async () => {
  const {button,listeners,requests,get} = setup();
  button.onclick();
  button.onclick();
  listeners.offline();
  await new Promise(resolve => setImmediate(resolve));
  assert.deepEqual(requests,['click']);
  assert.equal(get('linkState').dataset.ok,'false');
  await listeners.online();
  assert.equal(get('linkState').dataset.ok,'true');
  assert.deepEqual(requests.filter(Boolean),['click']);
});

test('page uses local scripts and styles without inline handlers', () => {
  const html = fs.readFileSync('index.html','utf8');
  assert.match(html, /<script defer src="\/remote.js"><\/script>/);
  assert.doesNotMatch(html, /<script>|<style>|\s(?:style|on\w+)=/i);
});

test('a stalled movement does not block the rest of the gesture', async () => {
  const {pad, listeners, requests} = setup(true, undefined, true);
  pad.onpointerdown(touch(0));
  pad.onpointermove(touch(22));
  listeners.frame();
  await new Promise(resolve => setTimeout(resolve, 320));
  pad.onpointermove(touch(39));
  listeners.frame();
  assert.deepEqual(requests, ['move','move']);
});

test('remote follows viewport expansion after PIN dismissal', () => {
  const events = {};
  const view = {scale:1,height:600,addEventListener(type,fn){events[type]=fn;}};
  const {document,get} = setup(false,view);
  const style = document.documentElement.style = {setProperty(k,v){this[k]=v;}};
  get('remote').hidden = false;
  get('login').hidden = true;
  view.height = 890;
  events.resize();
  assert.equal(style['--remote-height'],'890px');
});

test('WebSocket serializes input and never retries an uncertain click on HTTP', async () => {
  const sent = [];
  let ws;
  class Socket {
    constructor(url) {
      assert.equal(url,'ws://test.local:8765/ws');
      this.readyState = 1;
      ws = this;
    }
    send(text) { sent.push(JSON.parse(text).cmd); }
    close() {}
  }
  const {button, requests} = setup(true, undefined, false, Socket);
  button.onclick();
  button.dataset.c = 'right';
  button.onclick();
  assert.deepEqual(sent,['click']);
  ws.onmessage({data:'[200,{"result":"OK"}]'});
  await tick();
  assert.deepEqual(sent,['click','right']);
  ws.onclose();
  await tick();
  assert.deepEqual(requests,[]);
  button.dataset.c = 'esc';
  button.onclick();
  await tick();
  assert.deepEqual(requests,['esc']);
});

function socketSetup(performance) {
  const sent = [], sockets = [];
  class Socket {
    constructor() { this.readyState = 1; sockets.push(this); }
    send(text) { sent.push(JSON.parse(text)); }
    close() { this.readyState = 3; }
  }
  const remote = setup(true, undefined, false, Socket, performance);
  const ack = async (body='{"result":"OK"}') => { sockets.at(-1).onmessage({data:`[200,${body}]`}); await tick(); };
  return {...remote, sent, sockets, ack, names:() => sent.map(r => r.cmd)};
}

test('WebSocket limits motion in flight and sends a click right behind it', async () => {
  const {pad, listeners, button, names, ack} = socketSetup();
  pad.onpointerdown(touch(0));
  for (const x of [18,32,46,60]) {
    pad.onpointermove(touch(x));
    listeners.frame();
  }
  assert.deepEqual(names(),['move','move','move']);
  pad.onpointerup(touch(60));
  button.onclick();
  button.onclick();
  await ack();
  assert.deepEqual(names(),['move','move','move','move','click']);
  await ack(); await ack(); await ack();
  assert.equal(names().length,5);
  await ack();
  assert.deepEqual(names().slice(4),['click','click']);
  await ack();
});

test('drag frames overlap and release stays last', async () => {
  let now = 100;
  const {pad, names, ack} = socketSetup({now:()=>now});
  tap(pad); await ack();
  pad.onpointerdown(touch(10));
  for (const x of [24,34,44]) { pad.onpointermove(touch(x)); now += 20; }
  assert.deepEqual(names(),['click','dragStart','drag','drag']);
  pad.onpointerup(touch(44));
  for (let i=0;i<5;i++) await ack();
  assert.equal(names().at(-1),'dragEnd');
  assert.equal(names().filter(cmd => cmd === 'dragEnd').length,1);
});

test('a short stall keeps the socket and delivers the accumulated motion', async () => {
  let now = 100;
  const {pad, sent, sockets, requests, ack} = socketSetup({now:()=>now});
  pad.onpointerdown(touch(0));
  for (let x=10;x<=60;x+=10) { pad.onpointermove(touch(x)); now += 20; }
  assert.equal(sent.length,3);
  await new Promise(resolve => setTimeout(resolve,600));
  for (let i=0;i<3;i++) await ack();
  assert.equal(sockets.length,1);
  assert.deepEqual(requests,[]);
  assert.equal(sent.reduce((sum,r) => sum+r.x,0),120);
  pad.onpointerup(touch(60));
  await ack();
});

test('session check uses the open socket and does not hold back a click', async () => {
  const {listeners, button, names, requests, ack, get} = socketSetup();
  const check = listeners.pageshow();
  assert.deepEqual(names(),['session']);
  button.onclick();
  assert.deepEqual(names(),['session','click']);
  await ack('{"computerName":"Тестовый Mac"}');
  await ack();
  await check;
  assert.equal(get('linkState').textContent,'Тестовый Mac');
  assert.deepEqual(requests,[]);
});

test('returning from the background opens a fresh socket', () => {
  const {document, listeners, sockets} = socketSetup();
  document.hidden = true; listeners.visibilitychange();
  assert.equal(sockets[0].readyState,3);
  document.hidden = false; listeners.visibilitychange();
  assert.equal(sockets.length,2);
});

test('first WebSocket motion skips the timer and rapid samples are combined', async () => {
  const sent = [];
  let ws, now = 100;
  class Socket {
    constructor() { this.readyState = 1; ws = this; }
    send(text) { sent.push(JSON.parse(text)); }
    close() {}
  }
  const {pad} = setup(true, undefined, false, Socket, {now:()=>now});
  pad.onpointerdown(touch(0));
  pad.onpointermove(touch(10));
  assert.equal(sent.length,1);
  now += 4;
  pad.onpointermove(touch(14));
  assert.equal(sent.length,1);
  now += 12;
  pad.onpointermove(touch(22));
  assert.deepEqual(sent.map(r=>r.x),[20,24]);
  for (const _ of sent) ws.onmessage({data:'[200,{"result":"OK"}]'});
  await tick();
});

test('pointer acceleration is optional, precise when slow and farther when fast', async () => {
  const travel = async (enabled, step) => {
    const stored = {};
    const {pad, get, bodies} = setup(true,undefined,false,undefined,undefined,stored);
    assert.equal(get('acceleration').checked,true);
    get('acceleration').checked = enabled;
    get('acceleration').onchange();
    assert.equal(setup(true,undefined,false,undefined,undefined,stored).get('acceleration').checked,enabled);
    pad.onpointerdown({...touch(0),timeStamp:0});
    for (let i=1;i<=30;i++) pad.onpointermove({...touch(i*step),timeStamp:i*16});
    pad.onpointerup({...touch(30*step),timeStamp:496});
    for (let i=0;i<20;i++) await tick();
    return bodies.reduce((sum,b) => sum+b.x,0) / (30*step);
  };
  assert.equal(await travel(false,1),2);
  assert.equal(await travel(false,12),2);
  const slow = await travel(true,1), usual = await travel(true,8), fast = await travel(true,14);
  assert.ok(slow < 1.4,String(slow));
  assert.ok(usual > 1.7 && usual < 2.4,String(usual));
  assert.ok(fast > usual,String(fast));
});
