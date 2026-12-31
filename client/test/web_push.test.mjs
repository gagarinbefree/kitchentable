import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';

const script = name => readFileSync(new URL('../web/' + name, import.meta.url), 'utf8');
const scope = 'https://example.test/kitchentable/';
function browser({installed = true, permission = 'default'} = {}) {
  const events = [];
  let sub;
  const pushManager = {
    async getSubscription() { return sub; },
    async subscribe(options) {
      assert.equal(options.userVisibleOnly, true);
      events.push('subscribe');
      sub = {options, toJSON() { return {endpoint: this.endpoint, keys: {p256dh:'public',auth:'secret'}}; }, endpoint: 'https://web.push.apple.com/test', async unsubscribe() { sub = null; return true; }};
      return sub;
    }
  };
  const notification = {permission, async requestPermission() {
    events.push('prompt'); this.permission = 'granted'; return 'granted';
  }};
  const window = {Notification: notification, PushManager: {}};
  const context = {window, Notification: notification, document: {baseURI: scope}, URL, atob, Uint8Array,
    navigator: {userAgent: 'iPhone', standalone: installed, serviceWorker: {
      async register(url, opts) {
        events.push('register');
        assert.equal(url.href, scope + 'call-worker.js?v=3');
        assert.equal(opts.scope, scope);
        return {active: {scriptURL: url.href}, pushManager};
      }}}, isSecureContext: true, matchMedia: () => ({matches: false})};
  vm.runInNewContext(script('call-push.js'), context);
  return {api: window.ktCallPush, events};
}
test('iPhone requests permission in the tap and reuses the registration on relaunch', async () => {
  const {api, events} = browser();
  assert.equal(await api.current(), '');
  const enabling = api.enable('BA');
  assert.deepEqual(events, ['register', 'prompt']);
  assert.equal(await enabling, 'https://web.push.apple.com/test');
  assert.equal(await api.current(), 'https://web.push.apple.com/test');
  assert.deepEqual(JSON.parse(await api.subscription()), {endpoint:'https://web.push.apple.com/test',keys:{p256dh:'public',auth:'secret'}});
  await api.disable();
  assert.equal(await api.current(), '');
  assert.equal(events.filter(x => x === 'subscribe').length, 1);
});
test('Safari tab and denied permission do not prompt', async () => {
  for (const [options, status] of [[{installed: false}, 'install'], [{permission: 'denied'}, 'denied']]) {
    const {api, events} = browser(options);
    assert.equal(api.availability(), status);
    assert.equal(await api.enable('BA'), '');
    assert.deepEqual(events, ['register']);
  }
});
test('background push displays a notification and tapping opens the installed app scope', async () => {
  const handlers = {}, seen = [];
  let windows = [];
  const self = {registration: {scope, async showNotification(title, options) {seen.push([title, options.body]);}},
    clients: {async matchAll() {return windows;}, async openWindow(url) {seen.push(url);}},
    addEventListener: (type, callback) => {handlers[type] = callback;}};
  vm.runInNewContext(script('call-worker.js'), {self, URL});
  let done;
  const event = {waitUntil(p) {done = p;}, notification: {close() {}}};
  handlers.push(event); await done;
  handlers.push({...event,data:{text:()=>'{"type":"message"}'}}); await done;
  handlers.push({...event,data:{text:()=>'{"type":"photo"}'}}); await done;
  handlers.push({...event,data:{text:()=>'{"type":"roundVideo"}'}}); await done;
  handlers.push({...event,data:{text:()=>'{"type":"voice"}'}}); await done;
  handlers.push({...event,data:{text:()=>'{"type":"file"}'}}); await done;
  handlers.push({...event,data:{text:()=>'{"type":"contactApproval"}'}}); await done;
  handlers.push({...event,data:{text:()=>'{"type":"release"}'}}); await done;
  handlers.push({...event,data:{text:()=>'{"type":"release","language":"en"}'}}); await done;
  handlers.push({...event,data:{text:()=>'{"type":"message","language":"en"}'}}); await done;
  handlers.push({...event,data:{text:()=>'{"web_push":8030,"notification":{"lang":"en","data":{"type":"call","voice":true}}}'}}); await done;
  windows = [{url: scope + '../other/', focus() {assert.fail('unrelated app');}}];
  handlers.notificationclick(event); await done;
  windows.push({url: scope, focus() {seen.push('focused');}});
  handlers.notificationclick(event); await done;
  assert.deepEqual(seen, [['KitchenTable','Входящий звонок'],['KitchenTable','Новое сообщение'],['KitchenTable','Фото'],['KitchenTable','Видеокружок'],['KitchenTable','Голосовое сообщение'],['KitchenTable','Файл'],['KitchenTable','Заявка на добавление абонента'],['KitchenTable','Вышла новая версия KitchenTable'],['KitchenTable','A new version of KitchenTable is available'],['KitchenTable','New message'],['KitchenTable','Incoming voice call. Tap to answer.'],scope,'focused']);
});
test('ending a call dismisses only that invitation without waking a different session',async()=>{
  const handlers={},closed=[];
  const self={registration:{async getNotifications(){return ['old','new'].map(id=>({data:{id},close(){closed.push(id);}}));}},
    addEventListener(type,fn){handlers[type]=fn;}};
  vm.runInNewContext(script('call-worker.js'),{self,URL});
  let done;
  handlers.push({data:{text:()=>JSON.stringify({web_push:8030,notification:{data:{type:'call_ended',id:'old'}}})},waitUntil(p){done=p;}});
  await done;
  assert.deepEqual(closed,['old']);
  let replacement;
  self.registration.showNotification = async (_, options) => {replacement = options;};
  handlers.push({data:{text:()=>JSON.stringify({type:'call_ended',id:'old',replace:true})},waitUntil(p){done=p;}});
  await done;
  assert.equal(replacement.silent,true);
  assert.equal(replacement.tag,'kitchentable-call');
});
test('calls notify the visible PWA and clicking focuses it and rechecks the active call', async () => {
  const handlers = {}, notices = [], events = [];
  const page = {url: scope + 'index.html', visibilityState: 'visible',
    async focus() {events.push('focus');}, postMessage(message) {events.push(message.type);}};
  const self = {registration: {scope, async showNotification(title, options) {notices.push(options);}},
    clients: {async matchAll() {return [{url: scope + '../other/'}, page];}, async openWindow() {assert.fail('duplicate window');}},
    addEventListener(type, fn) {handlers[type] = fn;}};
  vm.runInNewContext(script('call-worker.js'), {self, URL});
  let done;
  const event = {waitUntil(p) {done = p;}};
  for (const voice of [true, false]) {
    const payload = JSON.stringify({web_push: 8030, notification: {data: {type: 'call', voice, expiresAt: Date.now() + 40000}}});
    handlers.push({...event, data: {text: () => payload}});
    await done;
    const notice = notices.at(-1);
    assert.equal(notice.tag, 'kitchentable-call');
    assert.match(notice.body, voice ? /голосовой/ : /видеозвонок/);
    handlers.notificationclick({...event, notification:{...notice, close(){}}});
    await done;
    assert.deepEqual(events.splice(0), ['incoming-call','focus','incoming-call']);
  }
  const group = {type: 'call', voice: false, groupVideo: true, expiresAt: Date.now()+40000};
  handlers.push({...event, data: {text: () => JSON.stringify({web_push: 8030, notification: {data: group}})}});
  await done;
  assert.match(notices.at(-1).body, /групповой видеозвонок/);
  assert.deepEqual(events.splice(0), ['incoming-call']);
  handlers.push({...event, data: {text: () => JSON.stringify({web_push: 8030, notification: {data: {type: 'call', expiresAt: Date.now()-10000}}})}});
  await done;
  assert.match(notices.at(-1).body, /Пропущен/);
  assert.deepEqual(events, []);
});
