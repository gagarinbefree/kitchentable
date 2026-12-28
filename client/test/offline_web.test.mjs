import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';

const scope='https://example.org/kitchentable/';
const source=readFileSync(new URL('../web/call-worker.js', import.meta.url),'utf8');

test('offline shell survives a failed upgrade and never intercepts other sites or API calls', async()=>{
  const events={}, entries=new Map();
  const self={registration:{scope},clients:{claim(){}},skipWaiting(){},addEventListener(key,fn){events[key]=fn;}};
  const caches={async open(key){
    if(!entries.has(key)) entries.set(key,new Set());
    const set=entries.get(key);
    return {
      async addAll(urls){ for(const url of urls)set.add(url.url??url.href??url); },
      async match(url){return set.has(url)?url:undefined;}
    };
  },async keys(){return [...entries.keys()]},async delete(key){entries.delete(key)}};
  vm.runInNewContext(source.replace('/*BUILD*/null',JSON.stringify({id:'123',paths:['index.html','main.js','assets/font.ttf']})),{self,caches,URL,Request});
  let pending;
  for(const name of ['install','activate']){
    events[name]({waitUntil(p){pending=p}});
    await pending;
  }
  function load(url,mode='cors',method='GET'){
    let response;
    events.fetch({request:{url,method,mode},respondWith(p){response=p}});
    return response;
  }
  assert.equal(await load(scope+'?peer=100001','navigate'),scope+'index.html');
  assert.equal(await load(scope+'assets/font.ttf'),scope+'assets/font.ttf');
  assert.equal(await load(scope+'main.js'),scope+'main.js');
  assert.equal(load(scope+'version.json?check=1'),undefined);
  assert.equal(load(scope+'main.js','cors','POST'),undefined);
  assert.equal(load('https://example.org/other/main.js'),undefined);
  assert.equal(load(scope+'desktop-check.html','navigate'),undefined);
  assert.equal(load('https://api.example.org/messages'),undefined);
  caches.open=async()=>({async addAll(){throw Error('offline')}});
  vm.runInNewContext(source.replace('/*BUILD*/null',JSON.stringify({id:'124',paths:['index.html']})),{self,caches,URL,Request});
  events.install({waitUntil(p){pending=p}});
  await assert.rejects(pending);
  assert.ok(entries.has('kitchentable-shell-123'));
});
