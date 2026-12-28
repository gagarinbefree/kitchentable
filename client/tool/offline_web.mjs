// Run on the final Flutter output. A changed asset changes the worker bytes,
// which lets the browser install the next complete release atomically.
import {createHash} from 'node:crypto';
import {readFileSync, readdirSync, writeFileSync} from 'node:fs';
import {join} from 'node:path';

const root = 'build/web';
const paths = readdirSync(root,{recursive:true,withFileTypes:true})
  .filter(entry=>entry.isFile())
  .map(entry=>join(entry.parentPath,entry.name).replaceAll('\\','/').split('build/web/').pop())
  .filter(name=>/^(?:assets\/|icons\/|canvaskit\/(?:chromium\/)?canvaskit\.(?:js|wasm)$|main(?:\.[\w-]+)*\.js$|index\.html$|flutter_bootstrap\.js$|call-push\.js$|favicon\.png$|winter-hat\.png$|manifest\.json$|precache_manifest\.json$)/.test(name))
  .sort();
for(const path of ['index.html','flutter_bootstrap.js','call-push.js']){
  if(!paths.includes(path)) throw Error('Missing '+path);
}
if(!paths.some(p=>p.startsWith('main.')) || !paths.some(p=>p.endsWith('canvaskit.wasm'))) throw Error('Missing Flutter runtime');
const file=join(root,'call-worker.js');
const worker=readFileSync(file,'utf8');
if(!worker.includes('/*BUILD*/null')) throw Error('Rebuild before packaging');
const hash=createHash('sha256').update(worker);
for(const path of paths) hash.update(path).update(readFileSync(join(root,path)));
const id=hash.digest('hex').slice(0,20);
writeFileSync(file,worker.replace('/*BUILD*/null',()=>JSON.stringify({id,paths})));
console.log('Packaged',paths.length,'offline assets for',id);
