const $ = id => document.getElementById(id);
let token = sessionStorage.getItem('token') || '';
const movedFingers = new Set();
const points = new Map(), pad = $('pad'), queue = [];
let motionTimer, motionStart, lastMotion = -Infinity;
let busy = 0, generation = 0, speed = 1;
let mode = 'idle', start, last, started, previousTap, holdTimer, heartbeat;
let dx = 0, dy = 0, motion = 'move', tapOK = false, second = false;
function setSpeed(value) {
  speed = Math.max(.5, Math.min(3, Number(value) || 1));
  $('speed').value = speed;
  $('factor').textContent = speed + '×';
}
try { setSpeed(localStorage.getItem('speed')); } catch { setSpeed(1); }
$('speed').oninput = () => {
  setSpeed($('speed').value);
  try { localStorage.setItem('speed', String(speed)); } catch {}
};
let accelerated = true, velocity = 0, movedAt;
try { accelerated = localStorage.getItem('acceleration') !== 'off'; } catch {}
$('acceleration').checked = accelerated;
$('acceleration').onchange = () => {
  accelerated = $('acceleration').checked;
  try { localStorage.setItem('acceleration', accelerated ? 'on' : 'off'); } catch {}
};
// Slow fingers move the pointer at 0.5 of the chosen speed, a usual pace keeps it, fast swipes approach 2.2.
function gain(distance, time) {
  const elapsed = Math.max(4, Math.min(100, time - movedAt || 16));
  movedAt = time;
  // Average out uneven touch timing.
  velocity = velocity*.6 + distance/elapsed*.4;
  const v = velocity ** 1.2;
  return accelerated ? .5 + 1.7*v/(v+1) : 1;
}
function clearGesture() {
  clearTimeout(motionTimer);
  motionTimer = motionStart = undefined;
  clearTimeout(holdTimer);
  clearInterval(heartbeat);
  mode = 'idle';
  dx = dy = 0;
  points.clear();
  $('trace').style.opacity = 0;
}
let mods = 0, composing = false;
const draft = $('draft');
let mirror = '', cursor = 0, toast;
function prime() { mirror = draft.value = ''; cursor = 0; composing = false; }
function notify(message) {
  clearTimeout(toast);
  $('status').textContent = translate(message);
  toast = setTimeout(() => { $('status').textContent = ''; }, 3200);
}
let macName = 'Mac';
function connection(ok, name) {
  if (ok && typeof name === 'string') macName = name.trim() || 'Mac';
  $('deviceName').textContent = macName;
  $('linkState').dataset.ok = String(ok);
  $('linkState').textContent = ok ? macName : translate('Нет связи с Mac');
}
function clearMods() {
  mods = 0;
  for (const b of $('keypad').querySelectorAll('[data-mod]')) b.setAttribute('aria-pressed','false');
}
function reset() {
  clearMods();
  generation++;
  queue.length = 0;
  previousTap = null;
  clearGesture();
}
function show() {
  $('login').hidden = !!token;
  $('remote').hidden = !token;
  $('keyboard').hidden = true;
  fitRemote();
  prime();
  if ($('prefs').open) $('prefs').close();
}
let socket, retryAt = 0;
const pending = [];
const isMotion = cmd => cmd === 'move' || cmd === 'scroll' || cmd === 'drag';
const isAction = cmd => !isMotion(cmd) && cmd !== 'session';
function hasRoom(cmd) {
  if (busy === 0) return true;
  if (socket?.readyState !== 1 || pending.length !== busy) return false;
  // The socket keeps order, so an action may follow motion without waiting for replies.
  // Two actions never overlap: at most one can have an unknown outcome.
  if (isAction(cmd)) return !pending.some(r => r.action);
  return busy < (queue.length > 1 ? 6 : 3);
}
function stopSocket(reason = new TypeError('Disconnected')) {
  const old = socket;
  socket = undefined;
  old?.close();
  for (const request of pending.splice(0)) request.reject(reason);
}
function connectSocket() {
  if (!token || document.hidden || !window.WebSocket ||
      socket || Date.now() < retryAt) return;
  let ws;
  try { ws = new window.WebSocket('ws://' + window.location.host + '/ws'); }
  catch { retryAt = Date.now()+2000; return; }
  socket = ws;
  ws.onclose = ws.onerror = () => {
    if (socket !== ws) return;
    retryAt = Date.now()+2000;
    stopSocket();
  };
  ws.onmessage = event => {
    if (socket !== ws || !pending.length) return;
    try {
      const [status, result] = JSON.parse(event.data);
      pending.shift().resolve({status,result});
    } catch { stopSocket(); }
  };
}
function socketCommand(data, signal) {
  // The server processes commands and returns replies in wire order.
  return new Promise((resolve,reject) => {
    pending.push({resolve,reject,action:isAction(data.cmd)});
    signal.addEventListener('abort', () => stopSocket(signal.reason), {once:true});
    try { socket.send(JSON.stringify(data)); } catch { stopSocket(); }
  });
}
show();
connectSocket();

let activeCommand;
async function api(path, data) {
  const controller = new AbortController();
  if (path === '/command') activeCommand = controller;
  if (path === '/command') connectSocket();
  const transport = path === '/command' && socket?.readyState === 1 ? 'WebSocket' : 'HTTP';
  // A short Wi-Fi stall is cheaper to wait out than to reconnect. Motion adds up meanwhile.
  let limit = 4500;
  if (transport === 'WebSocket' && !isAction(data.cmd)) limit = 2000;
  else if (data.cmd === 'move' || data.cmd === 'scroll') limit = 250;
  const timer = setTimeout(() => controller.abort(), limit);
  try {
    const headers = {'Content-Type':'application/json'};
    if (path === '/login' && window.navigator?.platform === 'MacIntel' && window.navigator.maxTouchPoints > 1)
      headers['X-Peng-Device'] = 'iPad';
    let status, result;
    if (transport === 'WebSocket') {
      ({status,result} = await socketCommand(data,controller.signal));
    } else {
      const response = await fetch(path, {method:'POST', headers,
        body:JSON.stringify(data), signal:controller.signal});
      result = await response.json();
      status = response.status ?? (response.ok ? 200 : 500);
    }
    if (status !== 200) {
      if (status === 403 && path !== '/login' && token === data.token) {
        token = '';
        sessionStorage.removeItem('token');
        reset(); show(); refreshPolicy();
        notify('Сеанс завершён. Введите PIN с Mac.');
      }
      throw Error(result.error || 'Ошибка соединения');
    }
    return result;
  } finally {
    if (!token) stopSocket();
    if (activeCommand === controller) activeCommand = undefined;
    clearTimeout(timer);
  }
}

const pin = $('pin');
const slots = Array.from($('digits').children);
function renderPin() {
  const clean = pin.value.replace(/[^0-9]/g,'').slice(0,6);
  if (pin.value !== clean) pin.value = clean;
  pin.setSelectionRange(clean.length,clean.length);
  for (const [i,slot] of slots.entries()) {
    const digit = clean[i] || '';
    slot.dataset.current = String(i === clean.length);
    if (slot.textContent === digit) continue;
    slot.replaceChildren();
    if (digit) {
      const glyph = document.createElement('span');
      glyph.textContent = digit;
      slot.append(glyph);
    }
  }
}
let autoTimer, pinRequired = true;
const english = {
  "Введите шестизначный PIN": "Enter the six-digit PIN",
  "из PengRemote на Mac": "from PengRemote on your Mac",
  "Шестизначный PIN с Mac": "Six-digit PIN from your Mac",
  "Подключиться ": "Connect ",
  "Проверка связи": "Checking connection",
  "Настройки и жесты": "Settings and gestures",
  "Назад": "Back",
  "Пуск или пауза": "Play or pause",
  "Вперёд": "Forward",
  "Тише": "Volume down",
  "Без звука": "Mute",
  "Громче": "Volume up",
  "На весь экран": "Full screen",
  "Клавиатура": "Keyboard",
  "Тачпад": "Trackpad",
  "Левая": "Left",
  "Правая": "Right",
  "Настройки": "Settings",
  "Готово": "Done",
  "Скорость курсора ": "Pointer speed ",
  "Ускорение курсора": "Pointer acceleration",
  "Медленное движение точнее, быстрое ведёт дальше.": "Slow moves are more precise, fast moves go further.",
  "Жесты": "Gestures",
  "Один палец": "One finger",
  "Тап для клика. Двойной тап с удержанием для перетаскивания.": "Tap to click. Double-tap and hold to drag.",
  "Два пальца": "Two fingers",
  "Тап для правого клика. Ведите для прокрутки, разводите для увеличения.": "Tap to right-click. Slide to scroll or pinch to zoom.",
  "Три пальца": "Three fingers",
  "Влево и вправо для смены рабочих столов. Вверх для обзора окон, вниз для окон приложения.": "Swipe left or right to switch desktops, up for Mission Control or down for app windows.",
  "В Safari откройте «Поделиться» → «На экран Домой».": "In Safari, choose Share → Add to Home Screen.",
  "Отключиться от Mac": "Disconnect from Mac",
  "К пульту": "Remote",
  "Текст на Mac": "Text on Mac",
  "Печатайте здесь": "Type here",
  "Не вводите пароли.": "Do not type passwords.",
  "Очистить": "Clear",
  "Пробел": "Space",
  "Буквы, цифры и знаки": "Letters, numbers and symbols",
  "Нет связи с Mac": "Mac disconnected",
  "Ошибка соединения": "Connection error",
  "Введите шестизначный PIN из PengRemote на Mac": "Enter the six-digit PIN from PengRemote on your Mac",
  "На Mac разрешено подключение без PIN": "Your Mac allows connections without a PIN",
  "Сеанс завершён. Введите PIN с Mac.": "Session ended. Enter the PIN from your Mac.",
  "Локальный выход. Для сброса всех сеансов остановите сервер.": "Signed out locally. Stop the server to end all sessions.",
  "Нет ответа от Mac. Проверьте подключение.": "No response from your Mac. Check the connection.",
  "Связь медленная. Повторите действие.": "Slow connection. Try again.",
  "Клавиша не отправлена. Проверьте соединение.": "Key not sent. Check the connection.",
  "Дождитесь отправки ввода": "Wait for typing to finish",
  "Для сочетания выберите клавишу на панели.": "Choose a key on the panel for this shortcut.",
  "Вставьте одну строку до 256 символов.": "Paste one line of up to 256 characters.",
  "Слишком много правок за раз. Измените меньший фрагмент.": "Too many edits. Change a smaller selection.",
  "Вставляйте текст по одной строке.": "Paste one line at a time.",
  "Жест короткий или по диагонали": "Swipe farther in a straight line",
  "Жест прерван на телефоне": "Gesture interrupted",
  "Язык": "Language",
  "Неверный PIN": "Incorrect PIN",
  "Нет такой страницы": "Page not found",
  "Слишком много запросов": "Too many requests",
  "Проверьте данные запроса": "Invalid request data",
  "Подождите минуту перед следующей попыткой": "Wait a minute before trying again",
  "Подключитесь заново": "Please reconnect",
  "Пульт занят": "Remote busy",
  "Громкость регулируется на телевизоре": "Adjust the volume on your TV",
  "Перетаскивание завершено": "Drag ended",
  "Повторная отправка отменена": "Duplicate input skipped",
  "Разрешите PengRemote управление в настройках универсального доступа Mac.": "Allow PengRemote in Accessibility settings on your Mac.",
  "Некорректный запрос": "Invalid request",
  "Неверный адрес": "Invalid address",
  "Недопустимый источник": "Invalid origin"
};
let language = 'ru';
function translate(text) {
  return language === 'en' ? english[text] ?? text : text;
}
const labels = [];
for (const el of document.querySelectorAll('body *:not(script)')) {
  for (const node of el.childNodes) {
    if (node.nodeType === 3 && Object.hasOwn(english, node.data)) {
      const original = node.data;
      labels.push(() => { node.data = translate(original); });
    }
  }
  for (const attr of ['aria-label','placeholder']) {
    const original = el.getAttribute(attr);
    if (original) labels.push(() => el.setAttribute(attr, translate(original)));
  }
}
function setLanguage(value) {
  language = value === 'en' ? 'en' : 'ru';
  document.documentElement.lang = $('language').value = language;
  for (const update of labels) update();
  if ($('linkState').dataset.ok === 'true') $('linkState').textContent = macName;
  else if ($('linkState').dataset.ok === 'false') connection(false);
  $('status').textContent = '';
  updatePrompt();
}
function updatePrompt() {
  $('prompt').textContent = translate(pinRequired ? 'Введите шестизначный PIN из PengRemote на Mac' : 'На Mac разрешено подключение без PIN');
}
$('language').onchange = () => {
  setLanguage($('language').value);
  try { localStorage.setItem('language', language); } catch {}
};
let savedLanguage;
try { savedLanguage = localStorage.getItem('language'); } catch {}
setLanguage(savedLanguage);

function changedPin() {
  renderPin();
  clearTimeout(autoTimer);
  if (pinRequired && pin.value.length === 6 && !pin.readOnly) {
    // Let the last digit settle and allow correction before sending.
    autoTimer = setTimeout(() => {
      if (!document.hidden && !$('login').hidden && pin.value.length === 6) $('pair').requestSubmit();
    }, 220);
  }
}
pin.oninput = changedPin;
pin.onclick = renderPin;
function fitPin() {
  const view = window.visualViewport;
  const login = $('login');
  if (!view || !pin.dataset.focused || login.hidden) {
    delete login.dataset.compact;
    return;
  }
  login.dataset.compact = view.height < 270 ? 'small' : 'regular';
  login.style.setProperty('--visible-top', view.offsetTop + 'px');
  login.style.setProperty('--visible-height', view.height + 'px');
}
window.visualViewport?.addEventListener('resize', () => { fitPin(); fitRemote(); });
window.visualViewport?.addEventListener('scroll', fitPin);
pin.onfocus = () => { pin.dataset.focused = 'yes'; renderPin(); fitPin(); };
pin.onblur = () => { delete pin.dataset.focused; setTimeout(fitPin, 180); };
pin.onpaste = event => {
  const raw = event.clipboardData?.getData('text');
  if (raw == null) return;
  event.preventDefault();
  const digits = raw.replace(/[^0-9]/g,'');
  if (digits) pin.value = digits.length >= 6 ? digits.slice(0,6) : (pin.value+digits).slice(0,6);
  changedPin();
};
function clearPin() {
  clearTimeout(autoTimer);
  pin.value = '';
  renderPin();
}
clearPin();
$('pair').onsubmit = async e => {
  e.preventDefault();
  clearTimeout(autoTimer);
  if ($('connect').disabled || (pinRequired && !/^[0-9]{6}$/.test(pin.value))) return;
  $('connect').disabled = pin.readOnly = true;
  try {
    const session = await api('/login', {pin:pin.value});
    token = session.token;
    sessionStorage.setItem('token', token);
    pin.blur?.();
    show();
    connectSocket();
    window.scrollTo(0,0);
    connection(true,session.computerName); $('status').textContent = '';
  } catch (e) { notify(e.message); }
  finally {
    clearPin();
    $('connect').disabled = pin.readOnly = false;
    if (!token && pinRequired) pin.focus();
  }
};

async function refreshPolicy() {
  try {
    const response = await fetch('/pairing',{cache:'no-store'});
    if (!response.ok || token) return;
    const required = (await response.json()).pinRequired !== false;
    if (required === pinRequired || token) return;
    pinRequired = required;
    clearPin();
    pin.disabled = $('pinField').hidden = !required;
    updatePrompt();
  } catch { /* Keep PIN required if the server is unreachable. */ }
}
async function checkSession() {
  if (!token && !document.hidden) return refreshPolicy();
  if (!token || document.hidden) return;
  connectSocket();
  if (socket?.readyState === 1) {
    // Commands in flight already prove the session. Otherwise this keeps the socket open.
    if (!busy && !queue.length) { queue.push({cmd:'session'}); await drain(); }
    return;
  }
  const current = token, checkedGeneration = generation;
  try {
    const session = await api('/session',{token:current});
    if (token === current && generation === checkedGeneration) connection(true,session.computerName);
  } catch (e) {
    if (token === current && generation === checkedGeneration) connection(false);
  }
}
$('settings').onclick = () => $('prefs').showModal();
$('done').onclick = () => $('prefs').close();
$('logout').onclick = async () => {
  const previous = token;
  token = ''; stopSocket(); sessionStorage.removeItem('token'); reset(); show(); refreshPolicy();
  try { await api('/logout',{token:previous}); }
  catch { notify('Локальный выход. Для сброса всех сеансов остановите сервер.'); }
};
setInterval(checkSession,15000);
window.addEventListener('pageshow',checkSession);
window.addEventListener('offline', () => {
  clearPin();
  if (!token) return;
  reset();
  activeCommand?.abort();
  stopSocket();
  show();
  connection(false);
});
window.addEventListener('online',() => { retryAt = 0; return checkSession(); });
async function drain() {
  while (queue.length && token && hasRoom(queue[0].cmd)) {
    busy++;
    const id = generation;
    const {done, ...item} = queue.shift();
    try {
      const result = await api('/command', {token, ...item});
      if (id === generation) done?.(result);
      if (id === generation && (item.cmd === 'session' || $('linkState').dataset.ok !== 'true')) {
        connection(true,result.computerName);
      }
    } catch (e) {
      if (id === generation && item.cmd === 'session') connection(false);
      else if (id === generation) {
        // Never replay uncertain deltas or release a click at an uncertain position.
        if (e.name === 'AbortError' && ['move','scroll'].includes(item.cmd)) {
          if (queue.every(next => ['move','scroll'].includes(next.cmd))) {
            queue.length = 0;
            dx = dy = 0;
            tapOK = false;
            connection(false);
            continue;
          }
        }
        reset(); prime();
        if (e.name === 'TypeError' || e.name === 'AbortError') {
          connection(false); notify('Нет ответа от Mac. Проверьте подключение.');
        } else notify(e.message);
      }
    } finally {
      busy--;
      scheduleMotion();
    }
  }
}

// Send from the pointer event when possible. A full window wakes on acknowledgement.
function scheduleMotion() {
  if (motionStart == null || !isMotion(motion) || !token || document.hidden ||
      socket?.readyState !== 1 || queue.length ||
      !hasRoom(motion) || !(Math.round(dx) || Math.round(dy))) return;
  const remaining = lastMotion + 14 - window.performance.now();
  if (remaining <= 0) flush();
  else if (motionTimer == null) {
    motionTimer = setTimeout(() => {
      motionTimer = undefined;
      scheduleMotion();
    }, Math.ceil(remaining));
  }
}

function flush(cmd) {
  if (!token || document.hidden) return;
  const clamp = n => Math.max(-150, Math.min(150, Math.round(n)));
  while (Math.round(dx) || Math.round(dy)) {
    if (queue.length >= 8) break;
    const x = clamp(dx), y = clamp(dy);
    const item = {cmd:motion,x,y};
    if (motionStart != null) {
      lastMotion = window.performance.now();
    }
    queue.push(item);
    dx -= x; dy -= y;
  }
  clearTimeout(motionTimer);
  motionTimer = motionStart = undefined;
  if (queue.length >= 8 && (cmd || Math.round(dx) || Math.round(dy))) {
    reset();
    notify('Связь медленная. Повторите действие.');
    return;
  }
  if (cmd) queue.push({cmd});
  drain();
}
function sendKeyboard(command) {
  const tail = queue[queue.length - 1];
  if (command.cmd === 'text' &&  tail?.cmd === 'text' &&
      tail.text.length + command.text.length <= 256 && !document.hidden && token && !$('keyboard').hidden) {
    tail.text += command.text;
    return true;
  }
  if (!token || document.hidden || $('keyboard').hidden || queue.length >= 16) {
    notify('Клавиша не отправлена. Проверьте соединение.');
    return false;
  }
  const bytes = crypto.getRandomValues(new Uint8Array(12));
  const id = Array.from(bytes, n => n.toString(16).padStart(2,'0')).join('');
  queue.push({...command, id});
  drain();
  return true;
}
$('openKeys').onclick = () => {
  if (!token || points.size) return;
  previousTap = null;
  $('remote').hidden = true;
  $('keyboard').hidden = false;
  $('letters').open = false;
  prime();
  window.scrollTo(0,0);
};
$('closeKeys').onclick = () => {
  if (queue.length) {
    notify('Дождитесь отправки ввода');
    return;
  }
  reset();
  show();
  $('openKeys').focus();
};
let enters = 0;
// Enter either sends the message or starts a new line. The length of the field on the Mac tells which.
function afterEnter() {
  const sent = mirror, turn = ++enters;
  const check = () => {
    if (turn !== enters || $('keyboard').hidden || composing || !mirror.startsWith(sent)) return;
    sendKeyboard({cmd:'field',done:({length}) => {
      if (turn !== enters || typeof length !== 'number' || length >= sent.trimEnd().length) return;
      if (composing || draft.value !== mirror || !mirror.startsWith(sent)) return;
      enters++;
      cursor = Math.max(0,cursor-splitText(sent).length);
      mirror = mirror.slice(sent.length);
      restoreMirror();
    }});
  };
  // Some apps need a moment to clear the field.
  setTimeout(check,250);
  setTimeout(check,900);
}
function pressKey(key) {
  if (sendKeyboard({cmd:'key',key,mods})) {
    const chars = splitText(mirror);
    if (!mods && key === 'backspace' && cursor > 0) chars.splice(--cursor,1);
    else if ((!mods && key === 'delete') || (mods === 16 && key === 'backspace')) chars.splice(cursor,1);
    else if (!mods && key === 'left') cursor = Math.max(0,cursor-1);
    else if (!mods && key === 'right') cursor = Math.min(chars.length,cursor+1);
    else if (!mods && (key === 'space' || key === 'return' || /^[a-z0-9]$/.test(key))) {
      chars.splice(cursor++,0,key === 'space' ? ' ' : key === 'return' ? '\n' : key);
    } else if (key === 'return') {
      if (mods === 1) chars.splice(cursor++,0,'\n');
    } else if (!(mods === 8 && key === 'c')) { chars.length = cursor = 0; }
    mirror = chars.join('');
    restoreMirror();
    if (key === 'return') afterEnter();
  }
  clearMods();
}
const punctuation = {
  '-':'minus','=':'equal','[':'lbracket',']':'rbracket','\\':'backslash',
  ';':'semicolon',"'":'quote',',':'comma','.':'period','/':'slash','`':'grave',' ':'space'
};
const segmenter = typeof Intl.Segmenter === 'function' ? new Intl.Segmenter(undefined,{granularity:'grapheme'}) : null;
const splitText = s => segmenter ? Array.from(segmenter.segment(s), x=>x.segment) : Array.from(s);
function restoreMirror() {
  draft.value = mirror;
  const pos = splitText(mirror).slice(0,cursor).join('').length;
  draft.setSelectionRange(pos,pos);
}
function commitInput() {
  if (composing || $('keyboard').hidden) return;
  const old = splitText(mirror), next = splitText(draft.value);
  if (draft.value === mirror) return;
  const caret = splitText(draft.value.slice(0,draft.selectionStart ?? draft.value.length)).length;
  let a = 0, end = old.length, stop = next.length;
  while (a < Math.min(caret,old.length,next.length) && old[a] === next[a]) a++;
  while (end > a && stop > a && old[end-1] === next[stop-1]) { end--; stop--; }
  const value = next.slice(a,stop).join('');
  if (mods) {
    restoreMirror();
    const key = /^[a-z0-9]$/i.test(value) ? value.toLowerCase() : punctuation[value];
    if (typeof key === 'string') pressKey(key);
    else { clearMods(); notify('Для сочетания выберите клавишу на панели.'); }
    return;
  }
  const actions = [];
  function press(key,count) {
    for (let left = count; left > 0; left -= 256) {
      actions.push(left === 1 ? {cmd:'key',key,mods:0} : {cmd:'repeat',key,count:Math.min(left,256)});
    }
  }
  const move = n => press(n > 0 ? 'right' : 'left',Math.abs(n));
  move(end-cursor);
  press('backspace',end-a);
  if (value === '\n') actions.push({cmd:'key',key:'return',mods:0});
  else if (value) {
    if (value.length > 256 || /[\x00-\x1f\x7f-\x9f\u2028\u2029]/.test(value)) {
      restoreMirror(); notify('Вставьте одну строку до 256 символов.'); return;
    }
    actions.push({cmd:'text',text:value});
  }
  move(caret-stop);
  if (actions.length + queue.length > 16) {
    restoreMirror(); notify('Слишком много правок за раз. Измените меньший фрагмент.'); return;
  }
  for(const action of actions) {
    if (!sendKeyboard(action)) { restoreMirror(); return; }
  }
  mirror = draft.value;
  cursor = caret;
  if (value === '\n') afterEnter();
}
// Forgets the text here and leaves the Mac alone.
$('clear').onclick = prime;
draft.oncompositionstart = () => { composing = true; };
draft.oncompositionend = () => { composing = false; commitInput(); };
draft.oninput = e => { if (!e.isComposing) commitInput(); };
draft.onbeforeinput = e => {
  if (composing || !e.cancelable) return;
  if (e.inputType === 'deleteContentBackward' && !draft.selectionEnd && cursor === 0) {
    e.preventDefault(); pressKey('backspace');
  }
  if (e.inputType === 'insertFromPaste' && e.data && /[\r\n]/.test(e.data)) {
    e.preventDefault(); notify('Вставляйте текст по одной строке.');
  }
};
$('keypad').onclick = e => {
  const b = e.target.closest('button');
  if (!b) return;
  if (b.dataset.mod) {
    const bit = Number(b.dataset.mod);
    mods ^= bit;
    if (mods & 15) $('letters').open = true;
    b.setAttribute('aria-pressed',String(!!(mods & bit)));
  } else if (b.dataset.key) {
    pressKey(b.dataset.key);
  }
};
function geometry() {
  const fingers = [...points.values()];
  const mean = axis => fingers.reduce((n, p) => n + p[axis], 0) / fingers.length;
  const [a,b] = fingers;
  return {x:mean('x'), y:mean('y'), span:b ? Math.hypot(a.x-b.x,a.y-b.y) : 0};
}
function beginDrag() {
  if (mode !== 'one' || !second) return;
  mode = motion = 'drag';
  tapOK = false;
  flush('dragStart');
  if (mode !== 'drag') return;
  heartbeat = setInterval(() => {
    if (!busy && !queue.length && mode === 'drag') {
      queue.push({cmd:'drag',x:0,y:0});
      drain();
    }
  }, 250);
}
function cancel() {
  const held = mode === 'drag';
  reset();
  if (held && !document.hidden) flush('dragEnd');
}
document.querySelectorAll('[data-c]').forEach(b => b.onclick = () => {
  if (points.size) return;
  previousTap = null;
  flush(b.dataset.c);
});
pad.oncontextmenu = e => e.preventDefault();
// Keep wheel input inside the pad and batch it at the same cadence as touch.
pad.addEventListener('wheel', e => {
  if (!token || document.hidden || $('remote').hidden || points.size || e.ctrlKey) return;
  e.preventDefault();
  const scale = e.deltaMode === 1 ? 16 : e.deltaMode === 2 ? 140 : 1;
  motion = 'scroll';
  dx = Math.max(-300,Math.min(300,dx - e.deltaX * scale));
  dy = Math.max(-300,Math.min(300,dy - e.deltaY * scale));
  previousTap = null;
}, {passive:false});
window.addEventListener('resize', () => {
  fitRemote();
  if (points.size) cancel();
});
pad.onpointerdown = e => {
  if (mode === 'blocked' || !token) return;
  if (e.pointerType === 'mouse' && e.button !== 0) {
    if (e.button === 2 && !points.size) {
      e.preventDefault();
      previousTap = null;
      flush('right');
    }
    return;
  }
  pad.setPointerCapture(e.pointerId);
  points.set(e.pointerId, {x:e.clientX, y:e.clientY});
  clearTimeout(holdTimer);
  if (mode === 'drag' || points.size > 3) {
    if (mode === 'drag') flush('dragEnd');
    clearInterval(heartbeat);
    mode = 'blocked';
    return;
  }
  if (points.size === 1 && motion === 'scroll' && (dx || dy)) flush();
  dx = dy = 0;
  velocity = 0;
  movedAt = e.timeStamp;
  movedFingers.clear();
  start = last = geometry();
  if (points.size === 1) {
    mode = 'one';
    motion = 'move';
    started = Date.now();
    tapOK = true;
    second = previousTap && started - previousTap.time < 320 &&
      Math.hypot(start.x-previousTap.x,start.y-previousTap.y) < 30;
    previousTap = null;
    if (second) holdTimer = setTimeout(beginDrag, 220);
  } else {
    previousTap = null;
    tapOK = tapOK && mode === 'one' && Date.now()-started < 180;
    mode = points.size === 2 ? 'two' : 'three';

  }
};
pad.onpointermove = e => {
  if (!points.has(e.pointerId) || mode === 'blocked') return;
  points.set(e.pointerId, {x:e.clientX,y:e.clientY});
  if (points.size === 1) {
    const r = pad.getBoundingClientRect();
    const style = $('trace').style;
    style.left = (e.clientX-r.left)+'px'; style.top = (e.clientY-r.top)+'px'; style.opacity = 1;
  }
  const now = geometry(), x = now.x-start.x, y = now.y-start.y;
  const distance = Math.hypot(x,y), spread = now.span-start.span;
  if (mode === 'three') {
    movedFingers.add(e.pointerId);
    if (movedFingers.size < 2 || Math.max(Math.abs(x),Math.abs(y)) < 32) return;
    let cmd;
    if (Math.abs(y) > 1.25*Math.abs(x)) cmd = y < 0 ? 'mission' : 'windows';
    else if (Math.abs(x) > 1.25*Math.abs(y)) {
      cmd = x < 0 ? 'spaceRight' : 'spaceLeft';
    }
    if (cmd) { mode = 'blocked'; flush(cmd); }
    return;
  }
  if (mode === 'two') {
    movedFingers.add(e.pointerId);
    if (distance > 4 || Math.abs(spread) > 7) tapOK = false;
    // Safari delivers each finger separately, even during parallel motion.
    if (movedFingers.size < 2 && Math.abs(spread) > distance) return;
    if (Math.abs(spread) >= 16 && Math.abs(spread) > 1.5*distance) mode = 'pinch';
    else if (distance >= 7 && distance > Math.abs(spread)*0.65) mode = motion = 'scroll';
    else return;
  }
  if (mode === 'pinch') {
    if (Math.abs(now.span-last.span) >= 30) {
      flush(now.span > last.span ? 'zoomIn' : 'zoomOut');
      last = now;
    }
    return;
  }
  if (mode === 'one' && tapOK) {
    if (distance < 5) return;
    tapOK = false;
    if (second) beginDrag();
  }
  const scale = mode === 'scroll' ? 1.5 :
    2*speed*gain(Math.hypot(now.x-last.x,now.y-last.y),e.timeStamp);
  // Bound what a stall can accumulate to fit the queue.
  dx = Math.max(-900,Math.min(900,dx + (now.x-last.x)*scale));
  dy = Math.max(-900,Math.min(900,dy + (now.y-last.y)*scale));
  last = now;
  if (isMotion(motion) && (Math.round(dx) || Math.round(dy))) {
    motionStart ??= window.performance?.now();
    scheduleMotion();
  }
};
pad.onpointerup = e => {
  if (!points.has(e.pointerId)) return;
  pad.onpointermove(e);
  points.delete(e.pointerId);
  clearTimeout(holdTimer);
  clearInterval(heartbeat);
  if (mode === 'one' && tapOK && Date.now()-started < 450) {
    flush(second ? 'secondClick' : 'click');
    if (!second) previousTap = {...start,time:Date.now()};
  } else if (mode === 'two' && tapOK && Date.now()-started < 320) {
    flush('right');
  } else if (mode === 'three') {
    notify('Жест короткий или по диагонали');
  } else if (mode === 'drag') flush('dragEnd');
  else if (mode !== 'blocked') flush();
  if (points.size) mode = 'blocked';
  else clearGesture();
};
pad.onpointercancel = pad.onlostpointercapture = e => {
  if (points.has(e.pointerId)) {
    if (mode === 'three') notify('Жест прерван на телефоне');
    cancel();
  }
};
document.addEventListener('visibilitychange', () => { if (!document.hidden) { retryAt = 0; checkSession(); } else {
  cancel();
  // iOS may freeze the socket in the background without closing it.
  stopSocket();
  if (!$('keyboard').hidden) show();
} });
window.addEventListener('pagehide', () => { clearPin(); cancel(); stopSocket(); });
window.addEventListener('blur', cancel);
setInterval(() => {
  if (motionStart != null && socket?.readyState === 1) return;
  if (!queue.length && hasRoom(motion) && (dx || dy)) flush();
}, 17);

$('connect').disabled = false;
function fitRemote() {
  const view = window.visualViewport;
  if (!view || $('remote').hidden || view.scale !== 1) return;
  document.documentElement.style.setProperty('--remote-height', view.height + 'px');
}
