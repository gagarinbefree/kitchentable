// Local integration peer; authenticates as a separate installation, never as Admin.
import { initializeApp } from 'firebase/app';
import { getAuth, signInWithCustomToken } from 'firebase/auth';
import { getFirestore, doc, getDoc, onSnapshot, collection, query, orderBy,
  runTransaction, writeBatch, serverTimestamp, setDoc, updateDoc, deleteDoc } from 'firebase/firestore';
import { readFileSync } from 'node:fs';
import { createHash, randomBytes } from 'node:crypto';
import { createInterface } from 'node:readline';

const config = JSON.parse(readFileSync(process.argv[2], 'utf8'));
const server = process.argv[3];
const key = randomBytes(32).toString('hex');
const access = await fetch(server + '/turn/credentials', {
  method: 'POST', headers: { Authorization: 'Bearer ' + key, 'X-Firebase-AppCheck': process.env.KT_TEST_APP_CHECK_TOKEN ?? '' }
}).then(async response => {
  if (!response.ok) throw new Error('TURN bootstrap: ' + response.status);
  return response.json();
});
const app = initializeApp({ apiKey: config.KT_FIREBASE_API_KEY, appId: config.KT_FIREBASE_APP,
  messagingSenderId: config.KT_FIREBASE_SENDER, projectId: config.KT_FIREBASE_PROJECT });
await signInWithCustomToken(getAuth(app), access.firebaseToken);
const db = getFirestore(app);
const number = access.number;
const slot = doc(db, 'callSlots/' + number);
const output = data => process.stdout.write(JSON.stringify(data) + '\n');
const event = data => output({ event: data });
let active, phase;
let nextIce = 0;
let unwatch = [];
const seen = new Set();
async function clear(id) {
  await runTransaction(db, async transaction => {
    if ((await transaction.get(slot)).data()?.id === id) transaction.delete(slot);
  });
}
onSnapshot(slot, { includeMetadataChanges: true }, snapshot => {
  if (snapshot.metadata.hasPendingWrites) return;
  const id = snapshot.data()?.id;
  if (active === id) return;
  unwatch.forEach(stop => stop());
  unwatch = [];
  active = id; phase = undefined; nextIce = 0; seen.clear();
  if (!id) return;
  const reference = doc(db, 'calls/' + id);
  unwatch.push(onSnapshot(reference, current => {
    const data = current.data();
    if (!data || data.state === 'ended') {
      event({ id, kind: 'ended' });
      clear(id).catch(error => output({ fatal: error.message }));
    } else if (data.state !== phase) {
      phase = data.state;
      if (phase === 'ringing' && data.callee === number) event({ id, kind: 'ring', peer: data.caller });
      if (phase === 'accepted') event({ id, kind: 'accepted' });
    }
  }, error => output({ fatal: 'call: ' + error.message })));
  unwatch.push(onSnapshot(query(collection(reference, 'signals'), orderBy('createdAt')), snapshot => {
    for (const document of snapshot.docs) {
      const data = document.data();
      if (data.sender !== number && !seen.has(document.id)) {
        seen.add(document.id);
        event({ id, kind: data.kind, data: data.data });
      }
    }
  }, error => output({ fatal: 'signals: ' + error.message })));
}, error => output({ fatal: 'slot: ' + error.message }));
setInterval(() => {
  if (active) updateDoc(slot, { updatedAt: serverTimestamp() }).catch(() => {});
}, 20000).unref();
async function invoke(method, args) {
  if (method === 'MyNumber') return number;
  if (method === 'VideoReady') return null;
  if (method === 'AcceptInvite') {
    const digest = createHash('sha256').update(Buffer.from(args[0], 'hex')).digest('hex');
    return runTransaction(db, async transaction => {
      const invitation = doc(db, 'contactInvites/' + digest);
      const data = (await transaction.get(invitation)).data();
      if (!data) throw new Error('Invite missing');
      transaction.update(invitation, { claimedBy: number });
      for (const [owner, peer] of [[number, data.owner], [data.owner, number]]) {
        transaction.set(doc(db, `subscribers/${owner}/contacts/${peer}`), { peer, hidden: false, invite: digest });
      }
      return data.owner;
    });
  }
  const id = args[0], reference = doc(db, 'calls/' + id);
  if (method === 'VideoStart') {
    const peer = args[1], batch = writeBatch(db);
    batch.set(reference, { caller: number, callee: peer, state: 'ringing', createdAt: serverTimestamp() });
    batch.set(slot, { id, peer, updatedAt: serverTimestamp() });
    batch.set(doc(db, 'callSlots/' + peer), { id, peer: number, updatedAt: serverTimestamp() });
    await batch.commit(); return null;
  }
  if (method === 'VideoAccept') {
    await updateDoc(reference, { state: 'accepted', acceptedAt: serverTimestamp() }); return null;
  }
  if (method === 'VideoEnd') {
    const current = await getDoc(reference);
    if (current.exists() && current.data().state !== 'ended') {
      await updateDoc(reference, { state: 'ended', endedAt: serverTimestamp() });
    }
    await clear(id); return null;
  }
  if (method === 'VideoIce') return access.iceServers;
  if (method === 'VideoSignal') {
    if (active !== id) throw new Error('Call is no longer active');
    if (args[1] === 'ice' && nextIce >= 128) return null;
    const signal = args[1] === 'ice' ? number + '_ice' + nextIce++ : args[1];
    await setDoc(doc(reference, 'signals', signal), {
      sender: number, kind: args[1], data: args[2], createdAt: serverTimestamp()
    }); return null;
  }
  throw new Error('Unknown method');
}
output({ ready: number });
for await (const line of createInterface({ input: process.stdin })) {
  const command = JSON.parse(line);
  try { output({ id: command.id, result: await invoke(command.method, command.args) }); }
  catch (error) { output({ id: command.id, error: error.message }); }
}
process.exit(0);
