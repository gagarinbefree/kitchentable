import { before, beforeEach, after, test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { initializeTestEnvironment, assertFails, assertSucceeds } from '@firebase/rules-unit-testing';
import { collection, collectionGroup, deleteDoc, doc, getDoc, getDocs, onSnapshot,
  orderBy, query, runTransaction, serverTimestamp, setDoc, Timestamp, updateDoc, where, writeBatch } from 'firebase/firestore';

let env;
const alice = 100001, bob = 100002, claire = 100003, firstGuest = 100004;
const group = 'groups/0123456789abcdefghij';
const member = n => group + '/groupMembers/' + n;
const messages = group + '/messages';
const db = n => env.authenticatedContext(String(n)).firestore();
const active = (n, name) => ({ number: n, state: 'active', displayName: name, joinedAt: serverTimestamp() });
const pending = n => ({ number: n, state: 'invited', invitedBy: alice, invitedAt: serverTimestamp(), announceJoin: true });
const header = () => ({ owner: alice, firstGuest, title: 'Кухня', createdAt: serverTimestamp() });
const selectHistory = (client, since) => query(collection(client, messages),
  where('sentAt', '>=', since), orderBy('sentAt', 'desc'));

before(async () => {
  env = await initializeTestEnvironment({ projectId: 'demo-kitchentable',
    firestore: { rules: readFileSync('firestore.rules', 'utf8') } });
});
beforeEach(async () => {
  await env.clearFirestore();
  await env.withSecurityRulesDisabled(async ctx => {
    const store = ctx.firestore();
    const batch = writeBatch(store);
    for (const [owner, peer] of [[alice, bob], [bob, alice], [alice, firstGuest], [firstGuest, alice]]) {
      batch.set(doc(store, `subscribers/${owner}/contacts/${peer}`), { peer, hidden: false });
    }
    await batch.commit();
  });
});
after(async () => { await env?.cleanup(); });

const news = 'groups/KitchenTableNews0001';
const reader = n => news + '/groupMembers/' + n;
async function seedNews() {
  await env.withSecurityRulesDisabled(async ctx => {
    const store = ctx.firestore();
    await setDoc(doc(store,news), {owner:alice, title:'Новости', createdAt:serverTimestamp(), news:true});
    for (const n of [alice,bob,firstGuest]) {
      await setDoc(doc(store,reader(n)), active(n,'Reader'));
    }
  });
}
test('news is reserved, even an owner cannot transfer or erase it',async()=>{
  const admin=db(alice);
  const batch=writeBatch(admin);
  batch.set(doc(admin,news),header());
  batch.set(doc(admin,reader(alice)),active(alice,'Admin'));
  batch.set(doc(admin,reader(firstGuest)),pending(firstGuest));
  await assertFails(batch.commit());
  await seedNews();
  await assertFails(updateDoc(doc(admin,news),{owner:bob}));
  await assertFails(updateDoc(doc(admin,news),{deleting:true}));
  await assertFails(deleteDoc(doc(admin,reader(alice))));
  await assertFails(setDoc(doc(admin,reader(alice)),{state:'excluded'}));
});
test('only admin renames news, preserving its identity, membership and exclusions',async()=>{
  await seedNews();
  const admin=db(alice), user=db(bob);
  const ref=doc(admin,news);
  await assertSucceeds(setDoc(doc(admin,reader(firstGuest)),{state:'excluded'}));
  await assertFails(updateDoc(doc(user,news),{title:'Other'}));
  for (const change of [{title:' '},{title:'a'.repeat(257)},{news:false},{owner:bob},
      {deleting:true},{createdAt:serverTimestamp()},{avatar:'fake'}]) {
    await assertFails(updateDoc(ref,{title:'Анонсы', ...change}));
  }
  await assertSucceeds(updateDoc(ref,{title:'Анонсы'}));
  const data=(await assertSucceeds(getDoc(doc(user,news)))).data();
  assert.equal(data.title,'Анонсы');
  assert.equal(data.news,true);
  assert.equal(data.owner,alice);
  await assertFails(getDoc(doc(db(firstGuest),news)));
  assert.equal((await getDoc(doc(admin,reader(firstGuest)))).data().state,'excluded');
  await assertFails(getDocs(collection(user,news+'/groupMembers')));
  await assertFails(setDoc(doc(collection(user,news+'/messages')),
    {sender:bob,authorName:'Reader',body:'Update',sentAt:serverTimestamp()}));
});
test('only admin posts news, ordinary readers can read and acknowledge but cannot impersonate or reply',async()=>{
  await seedNews();
  const admin=db(alice), user=db(bob);
  const path = news + '/messages/abcdef12345678901234';
  const post={sender:alice,authorName:'Reader',body:'Update',sentAt:serverTimestamp()};
  await assertSucceeds(setDoc(doc(admin,path),post));
  const sent=(await assertSucceeds(getDoc(doc(user,path)))).data().sentAt;
  await assertSucceeds(updateDoc(doc(user,reader(bob)),{readAt:sent,readId:'abcdef12345678901234'}));
  for(const payload of [post,{...post,sender:bob},{...post,sender:bob,...sealed(bob)},
       {...post,sender:bob,replyTo:'abcdef12345678901234'}]) {
    await assertFails(setDoc(doc(collection(user,news+'/messages')),payload));
  }
  await assertFails(deleteDoc(doc(user,path)));
  await assertFails(updateDoc(doc(user,path),{body:'edited'}));
  await assertFails(getDoc(doc(db(claire),path)));
  await assertFails(getDoc(doc(user,reader(firstGuest))));
  await assertFails(getDocs(query(collection(user,news+'/groupMembers'),where('state','==','active'))));
  await assertSucceeds(getDocs(collection(admin,news+'/groupMembers')));
});
test('news exclusion hides the group, cannot be undone by reader or invitation, admin can re-add directly',async()=>{
  await seedNews();
  const admin=db(alice), user=db(bob), key=reader(bob);
  const path=news+'/messages/01234567890123456789';
  await setDoc(doc(admin,path),{sender:alice,authorName:'Reader',body:'Before',sentAt:serverTimestamp()});
  await assertFails(deleteDoc(doc(user,key)));
  await assertFails(deleteDoc(doc(admin,key)));
  await assertFails(setDoc(doc(user,reader(firstGuest)),{state:'excluded'}));
  await assertSucceeds(setDoc(doc(admin,key),{state:'excluded'}));
  await assertFails(getDoc(doc(user,news)));
  await assertFails(getDoc(doc(user,path)));
  const mine=query(collectionGroup(user,'groupMembers'),where('number','==',bob));
  assert.equal((await getDocs(mine)).size,0);
  await assertFails(setDoc(doc(user,key),active(bob,'Self')));
  await assertFails(updateDoc(doc(user,key),{number:bob}));
  await assertFails(setDoc(doc(admin,key),pending(bob)));
  await assertFails(setDoc(doc(admin,reader(claire)),active(claire,'Unknown')));
  await assertSucceeds(setDoc(doc(admin,key),active(bob,'Reader')));
  assert.equal((await getDocs(mine)).size,1);
  await assertSucceeds(getDoc(doc(user,news)));
  await assertFails(getDoc(doc(user,path)));
  assert.equal((await getDoc(doc(user,'subscribers/'+bob+'/contacts/'+firstGuest))).exists(),false);
});

function create(client) {
  const batch = writeBatch(client);
  batch.set(doc(client, group), header());
  batch.set(doc(client, member(alice)), active(alice, 'Алиса'));
  batch.set(doc(client, member(firstGuest)), pending(firstGuest));
  return batch.commit();
}
const invite = owner => setDoc(doc(owner, member(bob)), pending(bob));
const notice = (number, name) => ({
  kind: 'memberJoined', sender: number, authorName: name, body: 'Приглашение принято', sentAt: serverTimestamp()
});
function accept(guest) {
  const ref = doc(collection(guest, messages));
  const batch = writeBatch(guest);
  batch.update(doc(guest,group), {lastAdmission:serverTimestamp()});
  batch.set(doc(guest, member(bob)), {...active(bob, 'Боб'), readId: ref.id, readAt: serverTimestamp()});
  batch.set(ref, notice(bob, 'Боб'));
  return batch.commit().then(() => ref.id);
}
const sealed = sender => ({
  body: 'Обновите KitchenTable для чтения сообщения',
  cipher: JSON.stringify({v:1,boxes:{[sender]:'A'.repeat(56)}})
});
test('only the owner and mutual contacts can watch a personal avatar version', async () => {
  const path = 'userAvatars/' + alice;
  const version = {version: 'v1'};
  await env.withSecurityRulesDisabled(ctx => setDoc(doc(ctx.firestore(), path), version));
  await assertSucceeds(getDoc(doc(db(alice), path)));
  await assertSucceeds(getDoc(doc(db(bob), path)));
  await assertFails(getDoc(doc(db(claire), path)));
  await assertFails(getDocs(collection(db(alice), 'userAvatars')));
  await assertFails(setDoc(doc(db(alice), path), version));
  await assertFails(deleteDoc(doc(db(bob), path)));
});

test('hiding chats is private, requires membership and cannot hide the administrator', async () => {
  const owner = db(alice), guest = db(bob);
  const folder = n => 'subscribers/' + n + '/hiddenChats';
  const path = folder(bob) + '/group:' + group.split('/')[1];
  const mark = () => ({at: serverTimestamp()});
  await create(owner);
  await invite(owner);
  await assertFails(setDoc(doc(guest, path), mark()));
  await accept(guest);
  await assertSucceeds(setDoc(doc(guest, path), mark()));
  await assertSucceeds(setDoc(doc(guest, path), mark()));
  await assertSucceeds(getDocs(collection(guest, folder(bob))));
  await assertFails(getDoc(doc(owner, path)));
  await assertFails(getDocs(collection(owner, folder(bob))));
  await assertFails(setDoc(doc(owner, path), mark()));
  await assertFails(deleteDoc(doc(owner, path)));
  await assertFails(setDoc(doc(guest, path), {at: Timestamp.fromMillis(1)}));
  await assertFails(setDoc(doc(guest, path), {...mark(), extra:true}));
  await assertFails(setDoc(doc(guest, folder(bob) + '/chat:' + alice), mark()));
  await assertFails(updateDoc(doc(guest, 'subscribers/' + bob + '/contacts/' + alice), {hidden:true}));
  await assertFails(setDoc(doc(owner, folder(alice) + '/chat:' + claire), mark()));
  const direct = doc(owner, folder(alice) + '/chat:' + bob);
  await assertSucceeds(setDoc(direct, mark()));
  await assertSucceeds(deleteDoc(direct));
  await deleteDoc(doc(owner, member(bob)));
  await assertFails(setDoc(doc(guest, path), mark()));
  await assertSucceeds(deleteDoc(doc(guest, path)));
});

test('only active group members can watch an avatar and no client can replace it', async () => {
  const path = 'groupAvatars/' + group.split('/')[1];
  await create(db(alice));
  await invite(db(alice));
  await assertFails(getDoc(doc(db(bob), path)));
  await assertFails(getDoc(doc(db(claire), path)));
  await accept(db(bob));
  await assertSucceeds(getDoc(doc(db(bob), path)));
  await assertFails(setDoc(doc(db(alice), path), {version: 'forged'}));
  await assertFails(deleteDoc(doc(db(bob), path)));
  await deleteDoc(doc(db(alice), member(bob)));
  await assertFails(getDoc(doc(db(bob), path)));
});

test('group accepts plain text but rejects malformed or mixed packets', async () => {
  const owner = db(alice);
  await create(owner);
  const write = (body) => setDoc(doc(collection(owner,messages)), {
    sender:alice,authorName:'Алиса',body,sentAt:serverTimestamp()
  });
  await assertSucceeds(write('plain'));
  await assertFails(write('   '));
  await assertFails(write('я'.repeat(16001)));
  for (const data of [{body:'plain',cipher:null},{...sealed(alice),cipher:'invalid'}, {...sealed(alice),body:'leak'}]) {
    await assertFails(setDoc(doc(collection(owner,messages)), {
      sender:alice,authorName:'Алиса',sentAt:serverTimestamp(),...data
    }));
  }
});
function post(client, sender, authorName, body) {
  const ref = doc(collection(client, messages));
  return setDoc(ref, { sender, authorName, ...(body.trim() ? sealed(sender) : {body}), sentAt: serverTimestamp() }).then(() => ref.id);
}

test('a suspended member cannot access a group and keeps membership after unblocking', async () => {
  const owner = db(alice), guest = db(bob);
  await create(owner);
  await invite(owner);
  const joined = await accept(guest);
  const reset = 'accountResets/' + bob;
  await env.withSecurityRulesDisabled(ctx => setDoc(doc(ctx.firestore(), reset), {
    session: 'unissued', banned: true
  }));
  await assertFails(getDoc(doc(guest, group)));
  await assertFails(getDoc(doc(guest, messages, joined)));
  await assertFails(post(guest, bob, 'Боб', 'new'));
  await assertSucceeds(getDoc(doc(owner, group)));
  await env.withSecurityRulesDisabled(ctx => deleteDoc(doc(ctx.firestore(), reset)));
  await assertSucceeds(getDoc(doc(guest, group)));
  await assertSucceeds(post(guest, bob, 'Боб', 'back'));
});

test('replies only reference visible posts by another member of this group', async () => {
  const owner = db(alice), guest = db(bob);
  await create(owner);
  const early = await post(owner, alice, 'Алиса', 'early');
  await invite(owner);
  const joined = await accept(guest);
  const original = await post(owner, alice, 'Алиса', 'source');
  const mine = await post(guest, bob, 'Боб', 'self');
  const reply = (store, sender, authorName, replyTo) => setDoc(doc(collection(store, messages)), {
    sender, authorName, replyTo, ...sealed(sender), sentAt: serverTimestamp()
  });
  for (const id of [mine, early, 'a'.repeat(20), 'bad/path', 7, null]) {
    await assertFails(reply(guest, bob, 'Боб', id));
  }
  await assertFails(reply(owner, alice, 'Алиса', joined));
  await assertSucceeds(reply(guest, bob, 'Боб', original));
  await env.withSecurityRulesDisabled(ctx => deleteDoc(doc(ctx.firestore(), messages, original)));
  await assertFails(reply(guest, bob, 'Боб', original));
});

test('creation transaction invites eight contacts atomically and is safe to retry', async () => {
  const invited = Array.from({ length: 8 }, (_, i) => 200010 + i);
  await env.withSecurityRulesDisabled(async ctx => {
    const db = ctx.firestore();
    const batch = writeBatch(db);
    for (const guest of invited) {
      batch.set(doc(db, `subscribers/${alice}/contacts/${guest}`), { peer: guest, hidden: false });
      batch.set(doc(db, `subscribers/${guest}/contacts/${alice}`), { peer: alice, hidden: false });
    }
    await batch.commit();
  });
  const owner = db(alice);
  async function createWithGuests(guests) {
    return runTransaction(owner, async tx => {
      if ((await tx.get(doc(owner, member(alice)))).exists()) return;
      tx.set(doc(owner, group), { ...header(), firstGuest: guests[0] });
      tx.set(doc(owner, member(alice)), active(alice, 'Alice'));
      for (const guest of guests) tx.set(doc(owner, member(guest)), pending(guest));
    });
  }
  await assertFails(createWithGuests([...invited.slice(0, 7), claire]));
  assert.equal((await getDoc(doc(owner, member(alice)))).exists(), false);
  await assertSucceeds(createWithGuests(invited));
  await assertSucceeds(createWithGuests(invited));
  for (const guest of invited) {
    const store = db(guest);
    const ownGroups = query(collectionGroup(store,'groupMembers'), where('number','==',guest));
    assert.equal((await getDocs(ownGroups)).size, 1);
    assert.equal((await getDoc(doc(store, group))).data().firstGuest, invited[0]);
  }
});

test('group creation is atomic; ownership can pass only to an active member', async () => {
  const owner = db(alice), guest = db(bob), stranger = db(claire);
  await assertFails(setDoc(doc(owner, group), header()));
  await assertFails(setDoc(doc(owner, member(alice)), active(alice, 'Алиса')));
  const missingInvite = writeBatch(owner);
  missingInvite.set(doc(owner, group), header());
  missingInvite.set(doc(owner, member(alice)), active(alice, 'Алиса'));
  await assertFails(missingInvite.commit());
  await assertFails(create(guest));
  await assertSucceeds(create(owner));
  await assertFails(getDocs(collection(stranger, 'groups')));
  await assertFails(getDoc(doc(stranger, group)));
  await assertFails(updateDoc(doc(owner, group), { title: '   ' }));
  await assertFails(updateDoc(doc(owner, group), { extra: 1 }));
  await assertSucceeds(updateDoc(doc(owner, group), { title: 'Встреча' }));
  await assertFails(deleteDoc(doc(owner, member(alice))));
  await invite(owner);
  await assertFails(updateDoc(doc(owner, group), { owner: bob }));
  await accept(guest);
  await assertFails(updateDoc(doc(guest, group), { owner: bob }));
  const handoff = writeBatch(owner);
  handoff.update(doc(owner, group), { owner: bob });
  handoff.delete(doc(owner, member(alice)));
  await assertSucceeds(handoff.commit());
  await assertSucceeds(updateDoc(doc(guest, group), { title: 'Новая встреча' }));
  await assertFails(setDoc(doc(db(firstGuest), member(firstGuest)), active(firstGuest, 'Гость')));
  await assertFails(getDoc(doc(owner, group)));
});

test('only the owner invites approved contacts; the recipient decides and discovers their invitations', async () => {
  const owner = db(alice), guest = db(bob), stranger = db(claire);
  await create(owner);
  await assertFails(getDoc(doc(env.unauthenticatedContext().firestore(), group)));
  await assertFails(setDoc(doc(owner, member(claire)), pending(claire)));
  await assertFails(invite(guest));
  await assertFails(accept(guest));
  await assertSucceeds(invite(owner));
  await assertSucceeds(getDoc(doc(guest, group)));
  const inbox = collectionGroup(guest, 'groupMembers');
  assert.equal((await getDocs(query(inbox, where('number', '==', bob)))).size, 1);
  await assertFails(getDocs(inbox));
  await assertFails(getDocs(query(collectionGroup(stranger, 'groupMembers'), where('number', '==', bob))));
  await assertFails(getDocs(collection(guest, group + '/groupMembers')));
  await assertFails(accept(owner));
  await assertSucceeds(deleteDoc(doc(guest, member(bob))));
  await assertFails(accept(guest));
  await invite(owner);
  await assertFails(setDoc(doc(guest, member(bob)), { ...active(bob, 'Боб'), joinedAt: Timestamp.fromMillis(1) }));
  await updateDoc(doc(owner, `subscribers/${alice}/contacts/${bob}`), { hidden: true });
  await assertFails(accept(guest));
  await updateDoc(doc(owner, `subscribers/${alice}/contacts/${bob}`), { hidden: false });
  await assertSucceeds(accept(guest));
  await assertFails(accept(guest));
  await assertFails(setDoc(doc(guest, member(claire)), { ...pending(claire), invitedBy: bob }));
  assert.equal((await getDocs(query(collection(guest, group + '/groupMembers'), where('state','==','active')))).size, 2);
});

test('only the owner can rename, remove a participant, or close the group', async () => {
  const owner = db(alice), guest = db(bob);
  await create(owner); await invite(owner); await accept(guest);
  const id = await post(owner, alice, 'Алиса', 'Секрет');
  await assertFails(updateDoc(doc(guest, group), {title:'Другое'}));
  await assertFails(updateDoc(doc(guest, group), {deleting:true}));
  await assertFails(deleteDoc(doc(guest, member(firstGuest))));
  await assertSucceeds(deleteDoc(doc(owner, member(bob))));
  await assertFails(getDoc(doc(guest, messages, id)));
  await invite(owner); await accept(guest);
  await assertSucceeds(updateDoc(doc(owner, group), {deleting:true}));
  await assertFails(updateDoc(doc(owner, group), {deleting:false}));
  await assertFails(updateDoc(doc(owner, group), {title:'Другое'}));
  await assertFails(post(guest, bob, 'Боб', 'Поздно'));
  await assertFails(getDoc(doc(owner, messages, id)));
  await assertFails(setDoc(doc(db(firstGuest),member(firstGuest)),active(firstGuest,'Гость')));
});

test('messages are immutable, attributed and readable only since the latest admission', async () => {
  const owner = db(alice), guest = db(bob), outsider = db(claire);
  await create(owner);
  const first = await post(owner, alice, 'Алиса', 'До вступления');
  await invite(owner);
  await assertFails(getDoc(doc(guest, messages, first)));
  await assertFails(post(guest, bob, 'Боб', 'До согласия'));
  const firstJoin = await accept(guest);
  const since = (await getDoc(doc(guest, member(bob)))).data().joinedAt;
  await assertFails(getDoc(doc(guest, messages, first)));
  await assertFails(getDocs(collection(guest, messages)));
  await assertFails(post(guest, alice, 'Алиса', 'Подмена'));
  await assertFails(post(guest, bob, 'Алиса', 'Подмена подписи'));
  await assertFails(post(guest, bob, 'Боб', ' '));
  const second = await post(guest, bob, 'Боб', 'Привет');
  assert.deepEqual((await getDocs(selectHistory(guest, since))).docs.map(d => d.id), [second, firstJoin]);
  await assertFails(getDoc(doc(outsider, messages, second)));
  await assertFails(updateDoc(doc(guest, messages, second), { body: 'Правка' }));
  await assertFails(deleteDoc(doc(owner, messages, second)));
  await assertSucceeds(deleteDoc(doc(guest, member(bob))));
  const away = await post(owner, alice, 'Алиса', 'В отсутствие');
  await assertFails(getDoc(doc(guest, messages, away)));
  await invite(owner);
  const secondJoin = await accept(guest);
  const fresh = (await getDoc(doc(guest, member(bob)))).data().joinedAt;
  await assertFails(getDocs(selectHistory(guest, since)));
  await assertFails(getDoc(doc(guest, messages, away)));
  assert.deepEqual((await getDocs(selectHistory(guest, fresh))).docs.map(d => d.id), [secondJoin]);
  assert.notEqual(firstJoin, secondJoin);
});

test('old invitations still work and admission updates are atomic', async () => {
  const owner = db(alice), guest = db(bob);
  await create(owner);
  const { announceJoin, ...oldInvite } = pending(bob);
  await setDoc(doc(owner, member(bob)), oldInvite);
  await assertFails(setDoc(doc(guest, member(bob)), active(bob, 'Боб')));
  await assertFails(updateDoc(doc(guest,group),{lastAdmission:serverTimestamp()}));
  const batch = writeBatch(guest);
  batch.update(doc(guest,group),{lastAdmission:serverTimestamp()});
  batch.set(doc(guest, member(bob)), active(bob, 'Боб'));
  await assertSucceeds(batch.commit());
  await assertFails(updateDoc(doc(guest,group),{lastAdmission:serverTimestamp()}));
  await deleteDoc(doc(guest, member(bob)));
  await setDoc(doc(owner, member(bob)), oldInvite);
  const id = await accept(guest);
  assert.equal((await getDoc(doc(owner, messages, id))).data().kind, 'memberJoined');
});

test('acceptance creates exactly one authenticated join notice with the membership', async () => {
  const owner = db(alice), guest = db(bob);
  await create(owner);
  await invite(owner);
  const person = doc(guest, member(bob)), msg = doc(collection(guest, messages));
  const joined = {...active(bob, 'Боб'), readAt:serverTimestamp(), readId:msg.id};
  await assertFails(setDoc(person, active(bob, 'Боб')));
  await assertFails(setDoc(person, joined));
  await assertFails(setDoc(msg, notice(bob, 'Боб')));
  for (const invalid of [{sender:alice}, {authorName:'Другой'}, {body:'Другое сообщение'}]) {
    const batch = writeBatch(guest);
    batch.update(doc(guest,group),{lastAdmission:serverTimestamp()});
    batch.set(person, joined);
    batch.set(msg, {...notice(bob, 'Боб'), ...invalid});
    await assertFails(batch.commit());
  }
  const duplicate = writeBatch(guest);
  duplicate.update(doc(guest,group),{lastAdmission:serverTimestamp()});
  duplicate.set(person, joined);
  duplicate.set(msg, notice(bob, 'Боб'));
  duplicate.set(doc(collection(guest, messages)), notice(bob, 'Боб'));
  await assertFails(duplicate.commit());
  const id = await accept(guest);
  const event = (await getDoc(doc(owner, messages, id))).data();
  assert.equal(event.authorName, 'Боб');
  assert.equal(event.kind, 'memberJoined');
  assert.ok(event.sentAt.isEqual((await getDoc(person)).data().joinedAt));
  await assertFails(setDoc(msg, notice(bob, 'Боб')));
});

test('read position belongs to the member and advances only to a visible persisted message', async () => {
  const owner=db(alice), guest=db(bob);
  await create(owner);
  const oldId=await post(owner,alice,'Алиса','До вступления');
  await invite(owner); await accept(guest);
  const id=await post(owner,alice,'Алиса','После вступления');
  const pos=async id=>({readId:id,readAt:(await getDoc(doc(owner,messages,id))).data().sentAt});
  const first=await pos(id);
  const ref=doc(guest,member(bob));
  await assertFails(updateDoc(doc(owner,member(bob)),first));
  await assertFails(updateDoc(ref,await pos(oldId)));
  await assertFails(updateDoc(ref,{...first,readId:'00000000000000000000'}));
  await assertSucceeds(updateDoc(ref,first));
  const second=await post(guest,bob,'Боб','Ответ');
  await assertSucceeds(updateDoc(ref,await pos(second)));
  await assertFails(updateDoc(ref,first));
  await assertFails(updateDoc(ref,{...first,displayName:'Изменено'}));
});

test('member can clear unread through a server-published group photo', async () => {
  const owner = db(alice), guest = db(bob);
  await create(owner);
  await invite(owner);
  await accept(guest);
  const photo = '7f94aadb-e5e1-41df-8636-2633d7d46130';
  await env.withSecurityRulesDisabled(ctx => setDoc(doc(ctx.firestore(), messages, photo), {
    sender: alice, authorName: 'Алиса', body: 'Фото', photoId: photo, sentAt: serverTimestamp()
  }));
  const message = await getDoc(doc(guest, messages, photo));
  const position = { readId: photo, readAt: message.data().sentAt };
  await assertFails(updateDoc(doc(owner, member(bob)), position));
  await assertFails(updateDoc(doc(guest, member(bob)), {...position, readId: '11111111-1111-1111-1111-111111111111'}));
  await assertFails(updateDoc(doc(guest, member(bob)), {...position, readAt: Timestamp.fromMillis(10)}));
  await assertSucceeds(updateDoc(doc(guest, member(bob)), position));
  const next = await post(owner, alice, 'Алиса', 'После фото');
  const nextAt = (await getDoc(doc(guest, messages, next))).data().sentAt;
  await assertSucceeds(updateDoc(doc(guest, member(bob)), {readId: next, readAt: nextAt}));
  await assertFails(updateDoc(doc(guest, member(bob)), position));
});

test('removal revokes a live history listener and prevents further sends', { timeout: 20000 }, async () => {
  const owner = db(alice), guest = db(bob);
  await create(owner);
  await invite(owner);
  await accept(guest);
  const since = (await getDoc(doc(guest, member(bob)))).data().joinedAt;
  const ready = Promise.withResolvers(), revoked = Promise.withResolvers();
  const delivered = [];
  const stop = onSnapshot(selectHistory(guest, since), {includeMetadataChanges: true}, snap => {
    delivered.push(...snap.docs.map(d => d.id));
    if (!snap.metadata.fromCache) ready.resolve();
  }, error => { ready.resolve(); revoked.resolve(error.code); });
  try {
    await ready.promise;
    await deleteDoc(doc(owner, member(bob)));
    const id = await post(owner, alice, 'Алиса', 'После удаления');
    assert.equal(await revoked.promise, 'permission-denied');
    assert.equal(delivered.includes(id), false);
    await assertFails(post(guest, bob, 'Боб', 'После удаления'));
    await assertFails(getDoc(doc(guest, messages, id)));
  } finally { stop(); }
});
