import { before, beforeEach, after, test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { initializeTestEnvironment, assertFails, assertSucceeds } from '@firebase/rules-unit-testing';
import { doc, getDoc, getDocs, collection, setDoc, updateDoc, deleteDoc, writeBatch,
  runTransaction, serverTimestamp, onSnapshot, query, where } from 'firebase/firestore';

let environment;
const a = 100001, b = 100004, c = 100009;
const digest = 'a'.repeat(64);
const token = '11111111-1111-4111-8111-111111111111';
const callId = '22222222-2222-4222-8222-222222222222';
const ownContact = (owner, peer) => `subscribers/${owner}/contacts/${peer}`;
const messagePath = (owner, id) => `subscribers/${owner}/messages/${id}`;
const client = (number) => environment.authenticatedContext(String(number)).firestore();

before(async () => {
  environment = await initializeTestEnvironment({
    projectId: 'demo-kitchentable',
    firestore: { rules: readFileSync('firestore.rules', 'utf8') }
  });
});
beforeEach(async () => {
  await environment.clearFirestore();
  await environment.withSecurityRulesDisabled(async context => {
    const db = context.firestore();
    await setDoc(doc(db, 'system/messageCounter'), { lastId: 0 });
    await setDoc(doc(db, ownContact(a, b)), { peer: b, hidden: false });
    await setDoc(doc(db, ownContact(b, a)), { peer: a, hidden: true });
    await setDoc(doc(db, 'deviceCredentials/private-digest'), { number: a });
  });
});
after(async () => { await environment?.cleanup(); });

test('only the backend can create and revoke a saved attachment', async () => {
  const path = 'subscribers/' + b + '/savedNotes/' + callId;
  const owner = doc(client(b), path);
  const photo = {sender:b, body:'Фото', photoId:callId, sentAt:serverTimestamp()};
  await assertFails(setDoc(owner, photo));
  await environment.withSecurityRulesDisabled(async context => {
    await setDoc(doc(context.firestore(), path), photo);
  });
  await assertSucceeds(getDoc(owner));
  await assertFails(getDoc(doc(client(a), path)));
  await assertFails(setDoc(owner, {box:'A'.repeat(60), sentAt:serverTimestamp(), revision:0}));
  await assertFails(deleteDoc(owner));
});

test('only linked devices of the owner can read or mutate saved messages and their profile', async () => {
  const owner = client(b), admin = client(a);
  const seat = environment.authenticatedContext(String(b), {device:'second'}).firestore();
  const path = 'subscribers/' + b + '/savedNotes/' + callId;
  const profile = 'subscribers/' + b + '/preferences/saved';
  const note = {box:'A'.repeat(60), sentAt:serverTimestamp(), revision:0};
  const details = {name:'Записки', photo:'', at:serverTimestamp()};
  await assertSucceeds(setDoc(doc(owner, path), note));
  await assertSucceeds(setDoc(doc(owner, profile), {photo:'YWJj', at:serverTimestamp()}));
  await assertSucceeds(setDoc(doc(owner, profile), {name:'Записки', at:serverTimestamp()}, {merge:true}));
  assert.equal((await getDoc(doc(seat, profile))).data().photo, 'YWJj');
  await assertSucceeds(setDoc(doc(owner, profile), details));
  await assertSucceeds(setDoc(doc(owner, 'subscribers/' + b + '/hiddenChats/saved'), {at:serverTimestamp()}));
  await assertSucceeds(setDoc(doc(owner, 'subscribers/' + b + '/preferences/pins'), {order:'saved,',at:serverTimestamp()}));
  await assertSucceeds(getDoc(doc(seat, path)));
  await assertSucceeds(getDoc(doc(seat, profile)));
  await assertSucceeds(getDocs(collection(seat, 'subscribers/' + b + '/savedNotes')));
  for (const other of [admin, client(c), environment.unauthenticatedContext().firestore()]) {
    await assertFails(getDocs(collection(other, 'subscribers/' + b + '/savedNotes')));
    for (const key of [path, profile]) {
      await assertFails(getDoc(doc(other, key)));
      await assertFails(setDoc(doc(other, key), key === path ? note : details));
      await assertFails(deleteDoc(doc(other, key)));
    }
    await assertFails(updateDoc(doc(other, path), {box:'B'.repeat(60), revision:1}));
    await assertFails(setDoc(doc(other, path.replace(callId, token)), note));
  }
  await assertFails(updateDoc(doc(owner, path), {body:'plaintext', revision:1}));
  await assertFails(updateDoc(doc(owner, path), {sentAt:serverTimestamp(), revision:1}));
  await assertFails(updateDoc(doc(owner, path), {photoId:token, revision:1}));
  await assertFails(updateDoc(doc(owner, path), {revision:2}));
  await assertFails(setDoc(doc(owner, profile), {...details, name:'a'.repeat(81)}));
  await assertSucceeds(updateDoc(doc(seat, path), {box:'B'.repeat(60), revision:1}));
  await assertSucceeds(deleteDoc(doc(seat, path)));
});

test('only the subscriber can sync a validated private pin order', async () => {
  const path = 'subscribers/' + a + '/preferences/pins';
  const mine = doc(client(a), path), other = doc(client(b), path);
  const write = order => ({order, at:serverTimestamp()});
  const mixed = 'group:0123456789abcdefghij,chat:100004,chat:100001,';
  await assertSucceeds(setDoc(mine, write(mixed)));
  const linked = environment.authenticatedContext(String(a), {device:'second'}).firestore();
  assert.equal((await assertSucceeds(getDoc(doc(linked, path)))).data().order, mixed);
  await assertFails(getDoc(other));
  await assertFails(setDoc(other, write('')));
  await assertFails(deleteDoc(other));
  await assertFails(getDoc(doc(environment.unauthenticatedContext().firestore(), path)));
  await assertFails(setDoc(mine, {...write(mixed), owner:b}));
  await assertFails(setDoc(mine, {order:mixed}));
  await assertFails(setDoc(mine, {order:mixed, at:1}));
  for (const bad of [false, ['chat:100004'], 'chat:0,', 'group:bad,', '../contacts,', 'chat:1,'.repeat(40000)]) {
    await assertFails(setDoc(mine, write(bad)));
  }
  await assertSucceeds(setDoc(mine, write('')));
});

test('a suspended number loses contacts, messages and calls on every device until restored', async () => {
  const reset = 'accountResets/' + b;
  const phone = client(b);
  const desktop = environment.authenticatedContext(String(b), {device:'desktop',session:''}).firestore();
  const path = ownContact(b, a);
  await environment.withSecurityRulesDisabled(async ctx => {
    const db = ctx.firestore();
    await updateDoc(doc(db, path), {hidden: false});
    await setDoc(doc(db, reset), {session:'private-unissued-generation',banned:true});
  });
  for (const device of [phone, desktop]) {
    await assertFails(getDoc(doc(device, path)));
    await assertFails(send(device, b, a));
    await assertFails(startCall(device, b, a, callId, device === desktop ? {callerDevice:'desktop'} : {}));
    await assertFails(getDoc(doc(device, reset)));
    await assertFails(deleteDoc(doc(device, reset)));
  }
  await assertSucceeds(getDoc(doc(client(a), ownContact(a, b))));
  await environment.withSecurityRulesDisabled(ctx => deleteDoc(doc(ctx.firestore(), reset)));
  await assertSucceeds(getDoc(doc(desktop, path)));
  await assertSucceeds(send(phone, b, a));
  await assertSucceeds(startCall(desktop, b, a, callId, {callerDevice:'desktop'}));
});

test('suspending a number disconnects an already open inbox', async () => {
  const inbox = collection(client(b), 'subscribers/' + b + '/contacts');
  await environment.withSecurityRulesDisabled(ctx => updateDoc(doc(ctx.firestore(), ownContact(b, a)), {hidden:false}));
  let stop;
  try {
    await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('Inbox still open')), 8000);
      let blocked = false;
      stop = onSnapshot(inbox, {includeMetadataChanges:true}, snapshot => {
        if (snapshot.metadata.fromCache || blocked) return;
        blocked = true;
        environment.withSecurityRulesDisabled(ctx => {
          const db = ctx.firestore();
          const batch = writeBatch(db);
          batch.set(doc(db, 'accountResets/' + b), {session:'private-generation', banned:true});
          batch.update(doc(db, ownContact(b, a)), {hidden:true});
          return batch.commit();
        }).catch(reject);
      }, error => {
        clearTimeout(timer);
        if (blocked && error.code === 'permission-denied') resolve();
        else reject(error);
      });
    });
  } finally { stop?.(); }
});

test('only the current session generation can access a recovered account', async () => {
  const reset = 'accountResets/' + a;
  const path = ownContact(a, b);
  const session = version => environment.authenticatedContext(String(a), {session: version}).firestore();
  await environment.withSecurityRulesDisabled(ctx => setDoc(doc(ctx.firestore(), reset), {session: 'new'}));
  await assertFails(getDoc(doc(client(a), path)));
  await assertFails(getDoc(doc(session('old'), path)));
  await assertSucceeds(getDoc(doc(session('new'), path)));
  await assertFails(send(session('old')));
  await assertSucceeds(send(session('new')));
  await assertFails(setDoc(doc(session('new'), reset), {session:'other'}));
  await assertFails(getDoc(doc(session('new'), 'deviceRequests/private')));
  await assertSucceeds(getDoc(doc(client(b), ownContact(b, a))));
});

test('only the subscriber can read removal notices and only the server can write them', async () => {
  const path = 'subscribers/' + a + '/removals/d42';
  await environment.withSecurityRulesDisabled(ctx => setDoc(doc(ctx.firestore(), path), {directId: 42}));
  await assertSucceeds(getDocs(collection(client(a), 'subscribers/' + a + '/removals')));
  await assertFails(getDoc(doc(client(b), path)));
  await assertFails(setDoc(doc(client(a), path), {directId: 43}));
  await assertFails(deleteDoc(doc(client(a), path)));
});

test('group contacts can message and call, while clients cannot create the relationship or change shared names', async () => {
  const guest = client(c), peer = client(a);
  const path = ownContact(c, a);
  const contact = {peer:a, hidden:false, groupName:'Alice'};
  await assertFails(setDoc(doc(guest, path), contact));
  await assertFails(send(guest, c, a));
  await assertFails(startCall(guest, c, a));
  await environment.withSecurityRulesDisabled(async ctx => {
    const store = ctx.firestore();
    const batch = writeBatch(store);
    batch.set(doc(store, path), contact);
    batch.set(doc(store, ownContact(a, c)), {peer:c, hidden:false, groupName:'Claire'});
    await batch.commit();
  });
  await assertFails(updateDoc(doc(guest, path), {hidden:true}));
  const reverse = ownContact(a, c);
  await assertSucceeds(updateDoc(doc(peer, reverse), {hidden:true}));
  await assertSucceeds(send(guest, c, a));
  assert.equal((await getDoc(doc(peer, reverse))).data().hidden, false);
  await assertSucceeds(startCall(guest, c, a));
  await assertFails(updateDoc(doc(guest, path), {groupName:'changed'}));
});

test('photo receipts and download queues are server-written and private', async () => {
  const queue = `subscribers/${b}/photoInbox/example`;
  const receipt = 'photoTransfers/example';
  await environment.withSecurityRulesDisabled(async ctx => {
    for (const path of [queue,receipt]) await setDoc(doc(ctx.firestore(),path),{sender:a});
  });
  await assertSucceeds(getDoc(doc(client(b),queue)));
  await assertSucceeds(getDoc(doc(client(a),receipt)));
  await assertFails(getDoc(doc(client(c),queue)));
  await assertFails(getDoc(doc(client(b),receipt)));
  await assertFails(setDoc(doc(client(b),queue),{sender:b}));
  await assertFails(updateDoc(doc(client(a),receipt),{delivered:99}));
});

test('push registrations are tied to the installation claim', async () => {
  const first='1'.repeat(64),second='2'.repeat(64);
  const active = device => environment.authenticatedContext(String(a),{device}).firestore();
  const path = 'subscribers/'+a+'/push/android_'+first;
  const payload = {token:'a'.repeat(80),updatedAt:serverTimestamp()};
  await assertSucceeds(setDoc(doc(active(first),path),payload));
  await assertSucceeds(setDoc(doc(active(first),path),{...payload,language:'en'}));
  await assertFails(setDoc(doc(active(second),path),{...payload,language:'ru'}));
  for (const language of ['es',null,42,'',true]) {
    await assertFails(setDoc(doc(active(first),path),{...payload,language}));
  }
  await assertFails(setDoc(doc(active(second),path),payload));
  await assertFails(getDoc(doc(active(second),path)));
  await assertFails(deleteDoc(doc(active(second),path)));
  await assertFails(setDoc(doc(client(a),path),payload));
  await assertFails(setDoc(doc(active(first),'subscribers/'+a+'/deviceSync/test'),{state:'ready'}));
  await assertFails(getDoc(doc(client(b),'subscribers/'+a+'/deviceSync/test')));
});

test('web call subscriptions are private to their installation', async () => {
  const path = `subscribers/${a}/push/web`;
  const value = { endpoint: 'https://web.push.apple.com/subscription', updatedAt: serverTimestamp() };
  const mine = doc(client(a), path);
  await assertSucceeds(setDoc(mine, value));
  const encrypted = {...value,p256dh:'B'+'A'.repeat(86),auth:'A'.repeat(22)};
  await assertSucceeds(setDoc(mine, encrypted));
  await assertSucceeds(setDoc(mine, {...encrypted,language:'en'}));
  await assertSucceeds(setDoc(mine, {...value,language:'ru'}));
  await assertFails(setDoc(mine, {...encrypted,language:'de'}));
  await assertFails(setDoc(mine, {...value,auth:encrypted.auth}));
  await assertFails(setDoc(mine, {...encrypted,p256dh:'bad'}));
  await assertFails(getDoc(doc(client(b), path)));
  await assertFails(setDoc(doc(client(b), path), value));
  await assertFails(setDoc(mine, { ...value, endpoint: 'https://localhost/private' }));
  await assertFails(setDoc(mine, { ...value, extra: true }));
  await assertSucceeds(deleteDoc(mine));
});

async function makeInvite(db, owner, value = digest) {
  const batch = writeBatch(db);
  batch.set(doc(db, `contactInvites/${value}`), { owner, claimedBy: 0, createdAt: serverTimestamp() });
  batch.set(doc(db, `contactInviteOwners/${owner}`), { digest: value });
  await batch.commit();
}
async function accept(db, scanner, value = digest) {
  return runTransaction(db, async transaction => {
    const invitation = doc(db, `contactInvites/${value}`);
    const data = (await transaction.get(invitation)).data();
    if (data.claimedBy === scanner) return data.owner;
    transaction.update(invitation, { claimedBy: scanner });
    transaction.set(doc(db, ownContact(data.owner, scanner)), { peer: scanner, hidden: false, invite: value });
    transaction.set(doc(db, ownContact(scanner, data.owner)), { peer: data.owner, hidden: false, invite: value });
    return data.owner;
  });
}
const marker = 'Обновите KitchenTable для чтения сообщения';
const packet = (sender, recipient) => JSON.stringify({v:1,boxes:{[sender]:'A'.repeat(56),[recipient]:'B'.repeat(56)}});
test('messaging keys are immutable, owner-published and readable only by contacts', async () => {
  const path = 'messagingKeys/' + a, mine = doc(client(a),path);
  const value = {key:'A'.repeat(42)+'E='};
  await assertSucceeds(getDoc(mine));
  await assertFails(setDoc(doc(client(b),path),value));
  for (const bad of [{key:'x'}, {key:42}, {...value,privateKey:'secret'}, {key:'A'.repeat(43)+'='}]) {
    await assertFails(setDoc(mine,bad));
  }
  await assertSucceeds(setDoc(mine,value));
  await assertSucceeds(getDoc(doc(client(b),path)));
  await assertFails(getDoc(doc(client(c),path)));
  await assertFails(getDoc(doc(environment.unauthenticatedContext().firestore(),path)));
  await assertFails(getDocs(collection(client(a),'messagingKeys')));
  await assertFails(updateDoc(mine,{key:'B'.repeat(42)+'E='}));
  await assertFails(deleteDoc(mine));
});
test('encrypted direct messages require matching ciphertext and a fixed placeholder', async () => {
  await assertFails(sendOnce(client(a), a, b, {body:'plain'}));
  await assertFails(sendOnce(client(a), a, b, {plain:'leak'}));
  await assertFails(sendOnce(client(a), a, b, {mirrorOverride:{cipher:packet(a,c)}}));
  await assertFails(sendOnce(client(a), a, b, {sentOverride:{body:'leak'}}));
  await assertFails(sendOnce(client(a), a, b, {body:packet(a,c)}));
});
test('direct plaintext is mirrored and retry-safe when key lookup is unavailable', async () => {
  const source='12';
  await environment.withSecurityRulesDisabled(async ctx=>{
    await setDoc(doc(ctx.firestore(),messagePath(a,source)),{sender:b,recipient:a,body:'old'});
    for(const id of [a,b]) await setDoc(doc(ctx.firestore(),'messagingKeys/'+id),{key:'B'.repeat(42)+'E='});
  });
  const options={clear:true,body:'Без ключа',replyTo:source};
  await assertFails(sendOnce(client(a),a,b,{...options,mirrorOverride:{body:'changed'}}));
  await assertFails(sendOnce(client(a),a,b,{...options,sentOverride:{body:'changed'}}));
  await assertFails(sendOnce(client(a),a,b,{...options,body:' '}));
  await assertFails(sendOnce(client(a),a,b,{...options,body:'я'.repeat(16001)}));
  await assertFails(sendOnce(client(a),a,b,{...options,replyTo:'11'}));
  await assertFails(sendOnce(client(a),a,b,{...options,partial:true}));
  await assertFails(sendOnce(client(a),a,b,{sentOverride:{plain:true}}));
  await assertSucceeds(sendOnce(client(a),a,b,options));
  assert.equal(await sendOnce(client(a),a,b,options),1);
  const copy=(await getDoc(doc(client(b),messagePath(b,1)))).data();
  assert.equal(copy.body,options.body);
  assert.equal(copy.replyTo,source);
  assert.equal(copy.cipher,undefined);
});
test('legacy plaintext send without a retry format marker remains compatible', async () => {
  await assertSucceeds(sendOnce(client(a),a,b,{clear:true,body:'hello',legacy:true}));
});
async function sendOnce(db, sender = a, recipient = b, options = {}) {
  return runTransaction(db, async transaction => {
    const request = doc(db, `subscribers/${sender}/sent/${token}`);
    const previous = await transaction.get(request);
    if (previous.exists()) {
      if (previous.data().body !== (options.body ?? packet(sender,recipient))) throw new Error('Conflicting token');
      return previous.data().id;
    }
    const state = await transaction.get(doc(db, 'system/messageCounter'));
    const id = state.data().lastId + 1;
    const body = options.body ?? packet(sender,recipient);
    const reply = options.replyTo === undefined ? {} : { replyTo: options.replyTo };
    const data = { id, sender, recipient, ...(options.clear ? {body} : {body: options.plain ?? marker, cipher: body}), token, sentAt: serverTimestamp(), ...reply };
    transaction.set(doc(db, 'system/messageCounter'), { lastId: id });
    transaction.set(doc(db, `messageCommits/${id}`), { sender, recipient, token });
    transaction.set(request, { id, recipient, body, ...(options.clear && !options.legacy ? {plain:true}:{}), ...reply, ...options.sentOverride });
    transaction.set(doc(db, messagePath(sender, id)), data);
    if (!options.partial) transaction.set(doc(db, messagePath(recipient, id)), {...data, ...options.mirrorOverride});
    transaction.update(doc(db, ownContact(recipient, sender)), { hidden: false });
    return id;
  });
}
async function send(db, sender = a, recipient = b, options = {}) {
  try {
    return await sendOnce(db, sender, recipient, options);
  } catch (error) {
    if (error.code !== 'permission-denied') throw error;
    const previous = await getDoc(doc(db, `subscribers/${sender}/sent/${token}`));
    if (!previous.exists()) throw error;
    if (previous.data().recipient !== recipient || previous.data().body !== (options.body ?? packet(sender,recipient))) {
      throw new Error('Conflicting token');
    }
    return previous.data().id;
  }
}
async function startCall(db, caller = a, callee = b, id = callId, extra = {}) {
  const batch = writeBatch(db);
  batch.set(doc(db, `calls/${id}`), { caller, callee, state: 'ringing', createdAt: serverTimestamp(), ...extra });
  batch.set(doc(db, `callSlots/${caller}`), { id, peer: callee, updatedAt: serverTimestamp() });
  batch.set(doc(db, `callSlots/${callee}`), { id, peer: caller, updatedAt: serverTimestamp() });
  return batch.commit();
}

test('only the recipient can acknowledge a committed message to the sender', async () => {
  const id = await send(client(a));
  for (const kind of ['delivered', 'read']) {
    const path = `subscribers/${a}/receipts/${b}/progress/${kind}`;
    const value = { id, token };
    await assertFails(setDoc(doc(client(a), path), value));
    await assertFails(setDoc(doc(client(c), path), value));
    await assertFails(setDoc(doc(client(b), path), { id: id + 1, token }));
    await assertFails(setDoc(doc(client(b), path + 'x'), value));
    await assertFails(setDoc(doc(client(c), path.replace('/' + b + '/', '/' + c + '/')), value));
    await assertSucceeds(setDoc(doc(client(b), path), value));
    await assertSucceeds(getDoc(doc(client(a), path)));
    await assertFails(getDoc(doc(client(c), path)));
    await assertFails(deleteDoc(doc(client(b), path)));
    await assertFails(updateDoc(doc(client(b), path), { id: 0 }));
  }
  const progress = `subscribers/${a}/receipts/${b}/progress`;
  await assertSucceeds(getDocs(collection(client(a), progress)));
  await assertFails(getDocs(collection(client(c), progress)));
});

test('contact lists, installation credentials and QR pointers stay private', async () => {
  const db = client(a);
  await assertSucceeds(getDocs(collection(db, `subscribers/${a}/contacts`)));
  await assertFails(getDocs(collection(client(c), `subscribers/${a}/contacts`)));
  await assertFails(getDoc(doc(client(c), ownContact(b, a))));
  await assertFails(getDoc(doc(db, 'deviceCredentials/private-digest')));
  await makeInvite(db, a);
  await assertFails(getDoc(doc(client(b), `contactInviteOwners/${a}`)));
  await assertFails(getDocs(collection(client(b), 'contactInvites')));
  await assertFails(getDocs(collection(environment.unauthenticatedContext().firestore(), `subscribers/${a}/contacts`)));
});

test('scanning clients cannot create a contact or approve their own request', async () => {
  await makeInvite(client(a), a);
  await assertFails(accept(client(c), c));
  const status = `subscribers/${c}/approval/current`;
  await assertSucceeds(getDoc(doc(client(c), status)));
  await assertFails(getDoc(doc(client(a), status)));
  await assertFails(setDoc(doc(client(c), status), { status: 'approved' }));
  await assertFails(getDoc(doc(client(c), 'approvalMail/' + digest)));
});

test('only the server publishes review cards, only the admin inbox can read them', async () => {
  const card = {kind:'contactApproval',approvalId:digest,target:c,status:'pending'};
  await assertFails(sendOnce(client(b), b, a, {mirrorOverride:card}));
  const path = messagePath(a, 42);
  await environment.withSecurityRulesDisabled(ctx => setDoc(doc(ctx.firestore(), path),
    {...card,id:42,sender:b,recipient:a,body:'request',sentAt:serverTimestamp()}));
  await assertSucceeds(getDoc(doc(client(a),path)));
  for (const n of [a,b,c]) {
    const db = client(n);
    if (n !== a) await assertFails(getDoc(doc(db,path)));
    await assertFails(updateDoc(doc(db,path),{status:'approved'}));
    await assertFails(setDoc(doc(db,'contactApprovals/'+digest),{status:'approved'}));
    await assertFails(getDoc(doc(db,'contactApprovals/'+digest)));
  }
});

test('an accepted QR cannot be reused to restore a privately hidden contact', async () => {
  await makeInvite(client(a), a);
  await environment.withSecurityRulesDisabled(async context => {
    const db = context.firestore();
    await setDoc(doc(db, ownContact(a, c)), { peer: c, hidden: false, invite: digest });
    await setDoc(doc(db, ownContact(c, a)), { peer: a, hidden: false, invite: digest });
  });
  await updateDoc(doc(client(a), ownContact(a, c)), { hidden: true });
  await assertFails(accept(client(c), c));
  assert.equal((await getDoc(doc(client(a), ownContact(a, c)))).data().hidden, true);
  const db = client(c);
  const batch = writeBatch(db);
  batch.set(doc(db, ownContact(a, c)), { peer: c, hidden: false, invite: digest });
  batch.set(doc(db, ownContact(c, a)), { peer: a, hidden: false, invite: digest });
  await assertFails(batch.commit());
});

test('forged contacts and self-acceptance are rejected', async () => {
  await assertFails(setDoc(doc(client(c), ownContact(a, c)), { peer: c, hidden: false, invite: digest }));
  await makeInvite(client(a), a);
  await assertFails(accept(client(a), a));
});

test('message creation is mirrored, immutable, idempotent and restores only the recipient', async () => {
  assert.equal(await assertSucceeds(send(client(a))), 1);
  assert.equal(await assertSucceeds(send(client(a))), 1);
  assert.equal((await getDocs(collection(client(b), `subscribers/${b}/messages`))).size, 1);
  assert.equal((await getDoc(doc(client(b), ownContact(b, a)))).data().hidden, false);
  await assert.rejects(send(client(a), a, b, { body: 'changed' }));
  await assertFails(getDoc(doc(client(c), messagePath(a, 1))));
  await assertFails(updateDoc(doc(client(a), messagePath(a, 1)), { body: 'changed' }));
  await assertFails(deleteDoc(doc(client(a), messagePath(a, 1))));
});

test('a legacy direct message can be referenced by its padded document key', async () => {
  const replyTo = '00000000000000000001';
  await environment.withSecurityRulesDisabled(async context => {
    const store = context.firestore();
    await setDoc(doc(store, 'system/messageCounter'), {lastId: 1});
    await setDoc(doc(store, messagePath(a,replyTo)), {id: 1, sender: b, recipient: a, body: 'old'});
  });
  await assertSucceeds(sendOnce(client(a), a, b, {replyTo}));
});

test('a reply must target a received message in the same dialogue and keep both copies identical', async () => {
  await environment.withSecurityRulesDisabled(async context => {
    const store = context.firestore();
    await setDoc(doc(store, 'system/messageCounter'), {lastId: 3});
    for (const [id, sender, recipient] of [[1,b,a], [2,a,b], [3,c,a]]) {
      await setDoc(doc(store, messagePath(a,id)), {id, sender, recipient, body: 'source'});
    }
  });
  for (const replyTo of ['2', '3', '4', 'bad/path', null, 1]) {
    await assertFails(sendOnce(client(a), a, b, {replyTo}));
  }
  await assertFails(sendOnce(client(a), a, b, {replyTo: '1', sentOverride: {replyTo: '2'}}));
  await assertFails(sendOnce(client(a), a, b, {replyTo: '1', mirrorOverride: {replyTo: '2'}}));
  await assertSucceeds(sendOnce(client(a), a, b, {replyTo: '1'}));
  for (const n of [a,b]) {
    const saved = (await getDoc(doc(client(n), messagePath(n,4)))).data();
    assert.equal(saved.replyTo, '1');
    assert.equal(saved.body, marker);
    assert.equal(saved.cipher, packet(a,b));
  }
});

test('partial sends, counter jumps and spoofed senders are rejected', async () => {
  await assertFails(send(client(a), a, b, { partial: true }));
  await assertFails(send(client(c), a, b));
  await assertFails(updateDoc(doc(client(a), 'system/messageCounter'), { lastId: 999 }));
  await assertFails(send(client(a), a, b, { body: 'x'.repeat(32001) }));
  await assertFails(send(client(a), a, b, { body: '   \n \t ' }));
  assert.equal((await getDoc(doc(client(a), 'system/messageCounter'))).data().lastId, 0);
});

test('new messages require a QR contact relationship', async () => {
  await assertFails(send(client(a), a, c));
});

test('group video invites and pair signaling stay bound to the selected devices', async () => {
  const device = (number, ch) => environment.authenticatedContext(String(number),
    {device: ch.repeat(64)}).firestore();
  const host = device(a, 'a'), guest = device(b, 'b'), other = device(b, 'c');
  const seat = 'calls/' + callId, pair = 'calls/' + token;
  const call = {caller:a, callee:b, callerDevice:'server', state:'ringing',
    conference:callId, conferenceLive:true, links:{}, createdAt:serverTimestamp()};
  await assertFails(setDoc(doc(host, seat), call));
  await environment.withSecurityRulesDisabled(async context => {
    const db = context.firestore();
    await setDoc(doc(db,seat),call);
    await setDoc(doc(db,pair), {caller:a, callee:b, callerDevice:digest, answeredBy:'b'.repeat(64),
      state:'accepted', conferenceLink:true, acceptedAt:serverTimestamp(), createdAt:serverTimestamp()});
  });
  const answer = {state:'accepted',answeredBy:'b'.repeat(64),answerAttempt:token,acceptedAt:serverTimestamp()};
  await assertFails(updateDoc(doc(guest,seat),{...answer,links:{[a]:token}}));
  await assertSucceeds(updateDoc(doc(guest,seat),answer));
  await assertFails(updateDoc(doc(other,seat),{state:'ended',endedAt:serverTimestamp()}));
  const signal = {kind:'answer',sender:b,data:'sdp',createdAt:serverTimestamp()};
  await assertSucceeds(setDoc(doc(host,pair+'/signals/offer'),{...signal,sender:a,kind:'offer'}));
  await assertFails(setDoc(doc(other,pair+'/signals/answer'),signal));
  await assertSucceeds(setDoc(doc(guest,pair+'/signals/answer'),signal));
  await assertFails(getDocs(collection(client(c),pair+'/signals')));
});

test('only the first answering installation can signal or hang up', async () => {
  const device = (number, ch) => environment.authenticatedContext(String(number),
    {device: ch.repeat(64)}).firestore();
  const first = device(b,'b'), second = device(b,'c'), caller = device(a,'a');
  await updateDoc(doc(first, ownContact(b,a)), {hidden:false});
  await assertSucceeds(startCall(caller, a,b,callId,{callerDevice:digest}));
  const path = 'calls/' + callId;
  const answer = {state:'accepted',acceptedAt:serverTimestamp(),answeredBy:'b'.repeat(64),answerAttempt:token};
  await assertFails(updateDoc(doc(second,path),answer));
  await assertSucceeds(updateDoc(doc(first,path),answer));
  await assertFails(updateDoc(doc(second,path),{...answer,answeredBy:'c'.repeat(64)}));
  const signal = {sender:b,kind:'answer',data:'sdp',createdAt:serverTimestamp()};
  await assertFails(setDoc(doc(second,path+'/signals/answer'),signal));
  await assertSucceeds(setDoc(doc(first,path+'/signals/answer'),signal));
  const end = {state:'ended',endedAt:serverTimestamp()};
  await assertFails(updateDoc(doc(second,path),end));
  await assertFails(updateDoc(doc(device(a,'d'),path),end));
  await assertSucceeds(updateDoc(doc(first,path),end));
});

test('calls require mutual visibility and acceptance before signaling', async () => {
  await assertFails(startCall(client(a)));
  await updateDoc(doc(client(b), ownContact(b, a)), { hidden: false });
  await assertSucceeds(startCall(client(a)));
  const call = `calls/${callId}`;
  await assertFails(getDoc(doc(client(c), call)));
  await assertFails(updateDoc(doc(client(a), call), { state: 'accepted', acceptedAt: serverTimestamp() }));
  const signal = { sender: a, kind: 'offer', data: 'sdp', createdAt: serverTimestamp() };
  await assertFails(setDoc(doc(client(a), `${call}/signals/offer`), signal));
  await assertSucceeds(updateDoc(doc(client(b), call), { state: 'accepted', acceptedAt: serverTimestamp() }));
  await assertSucceeds(setDoc(doc(client(a), `${call}/signals/offer`), signal));
  await assertSucceeds(getDocs(collection(client(b), `${call}/signals`)));
  await assertFails(setDoc(doc(client(c), `${call}/signals/${c}_ice0`), { ...signal, sender: c, kind: 'ice' }));
  await assertFails(startCall(client(a), a, b, '33333333-3333-4333-8333-333333333333'));
  await assertSucceeds(updateDoc(doc(client(b), call), { state: 'ended', endedAt: serverTimestamp() }));
  await assertFails(setDoc(doc(client(a), `${call}/signals/${a}_ice0`), { ...signal, kind: 'ice' }));
});

test('accepted calls have immutable, sender-specific signal slots and a two-minute setup window', async () => {
  const call = 'calls/' + callId;
  const db = client(a), peer = client(b);
  await updateDoc(doc(peer, ownContact(b, a)), { hidden: false });
  await startCall(db);
  await updateDoc(doc(peer, call), { state: 'accepted', acceptedAt: serverTimestamp() });
  const ice = sender => ({ sender, kind: 'ice', data: 'candidate', createdAt: serverTimestamp() });
  const slot = (db, id) => doc(db, call + '/signals/' + id);
  const batch = writeBatch(db);
  for (let i = 0; i < 128; ++i) batch.set(slot(db, a + '_ice' + i), ice(a));
  await assertSucceeds(batch.commit());
  await assertFails(setDoc(slot(db, a + '_ice128'), ice(a)));
  await assertFails(setDoc(slot(db, a + '_ice00'), ice(a)));
  await assertFails(setDoc(slot(db, a + '_ice0'), ice(a)));
  await assertFails(deleteDoc(slot(db, a + '_ice0')));
  await assertFails(setDoc(slot(db, b + '_ice0'), ice(a)));
  await assertSucceeds(setDoc(slot(peer, b + '_ice0'), ice(b)));
  await assertSucceeds(setDoc(slot(db, 'offer'), { ...ice(a), kind: 'offer' }));
  await assertSucceeds(setDoc(slot(peer, 'answer'), { ...ice(b), kind: 'answer' }));
  await assertFails(setDoc(slot(db, 'another-offer'), { ...ice(a), kind: 'offer' }));
  // Simulate elapsed server time, then reconnect the listener with a new Firestore client.
  await environment.withSecurityRulesDisabled(ctx =>
    updateDoc(doc(ctx.firestore(), call), { acceptedAt: new Date(Date.now() - 125000) }));
  const reconnect = client(b);
  assert.equal((await getDocs(collection(reconnect, call + '/signals'))).size, 131);
  await assertFails(setDoc(slot(reconnect, b + '_ice1'), ice(b)));
  await assertSucceeds(updateDoc(doc(reconnect, call), { state: 'ended', endedAt: serverTimestamp() }));
});

test('call history query is private and only the ringing callee can decline', async () => {
  await updateDoc(doc(client(b), ownContact(b, a)), { hidden: false });
  await startCall(client(a));
  for (const participant of [a, b, c]) {
    const pair = query(collection(client(participant), 'calls'),
      where('caller', '==', a), where('callee', '==', b));
    if (participant === c) await assertFails(getDocs(pair));
    else assert.equal((await assertSucceeds(getDocs(pair))).size, 1);
  }
  await assertFails(getDocs(collection(client(a), 'calls')));
  for (const [field, owner] of [['caller', a], ['callee', b]]) {
    const history = viewer => query(collection(client(viewer), 'calls'), where(field, '==', owner));
    assert.equal((await assertSucceeds(getDocs(history(owner)))).size, 1);
    await assertFails(getDocs(history(c)));
  }
  const decline = { state: 'ended', endedAt: serverTimestamp(), declined: true };
  await assertFails(updateDoc(doc(client(a), 'calls/' + callId), decline));
  await assertSucceeds(updateDoc(doc(client(b), 'calls/' + callId), decline));
  await assertFails(updateDoc(doc(client(b), 'calls/' + callId), { connectedAt: serverTimestamp() }));
});

test('voice mode is immutable and requires explicit voice acceptance by the callee', async () => {
  const start = extra => startCall(client(a), a, b, callId, extra);
  await assertFails(start({voice: true}));
  await updateDoc(doc(client(b), ownContact(b, a)), { hidden: false });
  for (const extra of [{voice: 'true'}, {voice: false}, {voice: true, voiceAccepted: true}, {voice: true, extra: 1}]) {
    await assertFails(start(extra));
  }
  await assertSucceeds(start({voice: true}));
  const path = 'calls/' + callId;
  const ref = doc(client(b), path);
  const accept = {state: 'accepted', acceptedAt: serverTimestamp()};
  await assertFails(updateDoc(ref, accept));
  await assertFails(updateDoc(ref, {...accept, voice: false, voiceAccepted: true}));
  const voice = {...accept, voiceAccepted: true};
  await assertFails(updateDoc(doc(client(a), path), voice));
  await assertFails(updateDoc(doc(client(c), path), voice));
  await assertSucceeds(updateDoc(ref, voice));
  await assertFails(updateDoc(ref, {connectedAt: serverTimestamp(), voice: false}));
  await assertSucceeds(updateDoc(ref, {connectedAt: serverTimestamp()}));
  await assertSucceeds(updateDoc(doc(client(a), path), {state: 'ended', endedAt: serverTimestamp()}));
});

test('connection time is server-stamped once after acceptance', async () => {
  await updateDoc(doc(client(b), ownContact(b, a)), { hidden: false });
  await startCall(client(a));
  const call = doc(client(a), 'calls/' + callId);
  await assertFails(updateDoc(call, { connectedAt: serverTimestamp() }));
  await assertFails(updateDoc(doc(client(b), 'calls/' + callId), { state: 'accepted', acceptedAt: serverTimestamp(), voiceAccepted: true }));
  await updateDoc(doc(client(b), 'calls/' + callId), { state: 'accepted', acceptedAt: serverTimestamp() });
  await assertFails(updateDoc(call, { connectedAt: new Date(0) }));
  await assertSucceeds(updateDoc(call, { connectedAt: serverTimestamp() }));
  await assertFails(updateDoc(call, { connectedAt: serverTimestamp() }));
});

test('a participant can refresh or release only their own call slot', async () => {
  await updateDoc(doc(client(b), ownContact(b, a)), { hidden: false });
  await startCall(client(a));
  await assertSucceeds(updateDoc(doc(client(a), `callSlots/${a}`), { updatedAt: serverTimestamp() }));
  await assertFails(getDoc(doc(client(a), `callSlots/${b}`)));
  await assertFails(deleteDoc(doc(client(a), `callSlots/${b}`)));
  await assertSucceeds(deleteDoc(doc(client(a), `callSlots/${a}`)));
});

test('concurrent retries create one mirrored message', async () => {
  const first = client(a);
  const second = client(a);
  const results = await Promise.all([send(first), send(second)]);
  assert.deepEqual(results, [1, 1]);
  assert.equal((await getDocs(collection(client(a), `subscribers/${a}/messages`))).size, 1);
  assert.equal((await getDoc(doc(client(a), 'system/messageCounter'))).data().lastId, 1);
});

test('the global counter does not reveal message participants or retry tokens', async () => {
  await send(client(a));
  const counter = (await getDoc(doc(client(c), 'system/messageCounter'))).data();
  assert.deepEqual(Object.keys(counter), ['lastId']);
  await assertFails(getDoc(doc(client(c), 'messageCommits/1')));
});

test('committed call slots permit both call and signal subscriptions', async () => {
  await updateDoc(doc(client(b), ownContact(b, a)), { hidden: false });
  const db = client(a);
  let stopSlot, stopCall, stopSignals;
  try {
    await new Promise((resolve, reject) => {
      const timer = setTimeout(() => reject(new Error('Call listeners timed out')), 10000);
      let callReady = false, signalsReady = false;
      const ready = () => {
        if (callReady && signalsReady) { clearTimeout(timer); resolve(); }
      };
      const failed = error => { clearTimeout(timer); reject(error); };
      stopSlot = onSnapshot(doc(db, `callSlots/${a}`), { includeMetadataChanges: true }, slot => {
        if (slot.metadata.hasPendingWrites || !slot.exists() || stopCall) return;
        stopCall = onSnapshot(doc(db, `calls/${slot.data().id}`), { includeMetadataChanges: true }, current => {
          if (!current.metadata.fromCache && current.exists()) { callReady = true; ready(); }
        }, failed);
        stopSignals = onSnapshot(collection(db, `calls/${slot.data().id}/signals`), { includeMetadataChanges: true }, current => {
          if (!current.metadata.fromCache) { signalsReady = true; ready(); }
        }, failed);
      }, failed);
      startCall(db).catch(failed);
    });
  } finally { stopSlot?.(); stopCall?.(); stopSignals?.(); }
});

test('FCM registration is private, belongs to the subscriber and has a strict schema', async () => {
  const db = client(a);
  const target = doc(db, `subscribers/${a}/push/android`);
  const value = { token: 't'.repeat(160), updatedAt: serverTimestamp() };
  await assertSucceeds(setDoc(target, value));
  await assertSucceeds(getDoc(target));
  await assertFails(getDoc(doc(client(b), `subscribers/${a}/push/android`)));
  await assertFails(setDoc(doc(client(b), `subscribers/${a}/push/android`), value));
  await assertFails(setDoc(target, { ...value, admin: true }));
  await assertFails(setDoc(target, { ...value, token: 't'.repeat(4097) }));
  await assertFails(setDoc(doc(db, `subscribers/${a}/push/arbitrary`), value));
  await assertFails(getDoc(doc(db, 'callPushes/private')));
  await assertFails(setDoc(doc(db, 'callPushes/forged'), { sentAt: serverTimestamp() }));
});
