"""Exercise real Android WebRTC against a synthetic audio/video peer on a local server."""
import argparse
import asyncio
import io
import json
import os
import secrets
import subprocess
import time
import uuid
from urllib.parse import urlparse
from xml.etree import ElementTree
import re

import websockets
import zxingcpp
from PIL import Image
from aiortc import (AudioStreamTrack, RTCConfiguration, RTCIceServer, RTCPeerConnection,
                    RTCSessionDescription, VideoStreamTrack)
from aiortc.sdp import candidate_from_sdp

import android_chat_smoke as ui


class Hub:
    def __init__(self, socket):
        self.socket = socket
        self.pending = {}
        self.events = asyncio.Queue()
        self.seq = 0

    async def send(self, frame):
        await self.socket.send(json.dumps(frame) + "\x1e")

    async def invoke(self, target, *args):
        self.seq += 1
        key = str(self.seq)
        future = self.pending[key] = asyncio.get_running_loop().create_future()
        await self.send(dict(type=1, invocationId=key, target=target, arguments=list(args)))
        return await asyncio.wait_for(future, 12)

    async def listen(self):
        async for batch in self.socket:
            for item in batch.split("\x1e"):
                if not item:
                    continue
                frame = json.loads(item)
                if frame.get("type") == 3:
                    future = self.pending.pop(frame["invocationId"], None)
                    if future is not None and not future.done():
                        if "error" in frame:
                            future.set_exception(RuntimeError(frame["error"]))
                        else:
                            future.set_result(frame.get("result"))
                elif frame.get("target") == "VideoEvent":
                    await self.events.put(frame["arguments"][0])

    async def keepalive(self):
        while True:
            await asyncio.sleep(8)
            await self.send({"type": 6})


def scan_invite(device):
    ui.click(device, "Меню")
    ui.click(device, "Добавить абонента")
    ui.displayed(device, "Сканировать QR")
    for _ in range(12):
        png = subprocess.check_output([ui.ADB, "-s", device, "exec-out", "screencap", "-p"])
        for code in zxingcpp.read_barcodes(Image.open(io.BytesIO(png))):
            if code.text.startswith("kitchentable://contact/"):
                return urlparse(code.text).path.rsplit("/", 1)[1]
        time.sleep(.3)
    raise RuntimeError("No KitchenTable QR on test screen")


def terminate_background_process(device):
    owner = ui.shell(device, 'am', 'get-current-user').strip()
    ui.shell(device, 'input', 'keyevent', 'KEYCODE_HOME')
    time.sleep(1)
    ui.shell(device, 'am', 'kill', '--user', owner, ui.PACKAGE)
    deadline = time.monotonic() + 10
    while time.monotonic() < deadline:
        rows = ui.shell(device, 'ps', '-A', '-o', 'USER,NAME').splitlines()
        if not any(row.split()[0].startswith('u' + owner + '_') and
                   row.split()[-1].split(':')[0] == ui.PACKAGE for row in rows if row.split()):
            print('Android application process is absent; package is not force-stopped.', flush=True)
            return
        time.sleep(.3)
    raise AssertionError('Android process is still running')


def notification_action(device, answer):
    deadline = time.monotonic() + 30
    found = False
    while time.monotonic() < deadline:
        dump = ui.shell(device, 'dumpsys', 'notification', '--noredact')
        record = re.search(r'NotificationRecord[^\n]*pkg=' + re.escape(ui.PACKAGE) + r'[^\n]*id=42\b', dump)
        if record:
            found = True
            break
        time.sleep(.5)
    if not found:
        raise AssertionError('FCM did not post the system incoming-call notification')
    print('FCM system incoming-call notification received with the app process terminated.', flush=True)
    audio_deadline = time.monotonic() + 3
    ringing = False
    while time.monotonic() < audio_deadline:
        audio = ui.shell(device, 'dumpsys', 'audio')
        ringing = any('USAGE_NOTIFICATION_RINGTONE' in row and 'state:started' in row for row in audio.splitlines())
        if ringing: break
        time.sleep(.2)
    if not ringing:
        details = '\n'.join(row for row in audio.splitlines() if 'RINGTONE' in row or 'state:started' in row)
        raise AssertionError('System ringtone playback was not active: ' + details[-1000:])
    print('Android audio system is actively playing the incoming-call ringtone.', flush=True)
    if answer is None: return
    ui.shell(device, 'cmd', 'statusbar', 'expand-notifications')
    words = ('Answer', 'Принять', 'Ответить') if answer else ('Decline', 'Отклонить')
    while time.monotonic() < deadline:
        raw = ui.shell(device, 'uiautomator dump /sdcard/kt-notification.xml >/dev/null 2>&1; cat /sdcard/kt-notification.xml')
        start = raw.find('<?xml')
        if start >= 0:
            for node in ElementTree.fromstring(raw[start:]).iter('node'):
                if node.get('package') == 'com.android.systemui' and any(
                        word in ui.label(node) for word in words) and node.get('enabled') == 'true':
                    ui.tap(device, node)
                    return
        time.sleep(.3)
    raise AssertionError('System notification action is missing')


async def conversation(hub, number, device, *, android_calls, relay, background=False):
    if android_calls:
        await asyncio.to_thread(ui.click, device, "Видеозвонок")
        ring = await asyncio.wait_for(hub.events.get(), 10)
        assert ring['kind'] == 'ring'
        call_id = ring['id']
        await hub.invoke('VideoAccept', call_id)
    else:
        if background:
            await asyncio.to_thread(terminate_background_process, device)
        call_id = str(uuid.uuid4())
        await hub.invoke("VideoStart", call_id, number)
        if background:
            await asyncio.to_thread(notification_action, device, True)
        else:
            await asyncio.to_thread(ui.click, device, "Принять")
        accepted = await asyncio.wait_for(hub.events.get(), 30 if background else 12)
        assert accepted['kind'] == 'accepted' and accepted['id'] == call_id

    servers = await hub.invoke("VideoIce", call_id)
    ice = [RTCIceServer(**x) for x in servers]
    if relay and not any(x.credential for x in ice):
        raise RuntimeError("Relay test requires TURN credentials")
    pc = RTCPeerConnection(RTCConfiguration(iceServers=ice))
    pc.addTrack(AudioStreamTrack())
    pc.addTrack(VideoStreamTrack())
    received = {kind: asyncio.Event() for kind in ('audio', 'video')}
    consumers = []

    async def consume(track):
        for _ in range(8):
            await track.recv()
        received[track.kind].set()

    @pc.on("track")
    def on_track(track):
        consumers.append(asyncio.create_task(consume(track)))

    async def send_sdp(description):
        await pc.setLocalDescription(description)
        sdp = pc.localDescription.sdp
        if relay:
            lines = sdp.splitlines()
            if not any(' typ relay ' in x for x in lines):
                raise RuntimeError("Peer did not gather a TURN relay candidate")
            sdp = '\r\n'.join(x for x in lines if not x.startswith('a=candidate:') or ' typ relay ' in x) + '\r\n'
        await hub.invoke('VideoSignal', call_id, description.type, sdp)

    try:
        if not android_calls:
            await send_sdp(await pc.createOffer())
        early = []
        async with asyncio.timeout(65):
            while not all(flag.is_set() for flag in received.values()):
                try:
                    event = await asyncio.wait_for(hub.events.get(), .3)
                except TimeoutError:
                    continue
                if event['id'] != call_id:
                    continue
                kind = event['kind']
                if kind in ('offer', 'answer'):
                    sdp = event['data']
                    if relay:
                        sdp = '\r\n'.join(x for x in sdp.splitlines() if not x.startswith('a=candidate:') or ' typ relay ' in x) + '\r\n'
                    await pc.setRemoteDescription(RTCSessionDescription(sdp, kind))
                    for candidate in early:
                        await pc.addIceCandidate(candidate)
                    early.clear()
                    if kind == 'offer':
                        await send_sdp(await pc.createAnswer())
                elif kind == 'ice':
                    item = json.loads(event['data'])
                    candidate = candidate_from_sdp(item['candidate'].removeprefix('candidate:'))
                    if relay and candidate.type != 'relay':
                        continue
                    candidate.sdpMid = item['sdpMid']
                    candidate.sdpMLineIndex = item['sdpMLineIndex']
                    if pc.remoteDescription:
                        await pc.addIceCandidate(candidate)
                    else:
                        early.append(candidate)
                elif kind in ('ended', 'timeout'):
                    raise RuntimeError("Android ended the call before media arrived")
        stats = await pc.getStats()
        sent = {r.kind for r in stats.values() if r.type == 'outbound-rtp' and r.packetsSent > 0}
        assert sent == {'audio', 'video'}, sent
        await asyncio.to_thread(ui.click, device, "Выключить микрофон")
        await asyncio.to_thread(ui.displayed, device, "Включить микрофон")
        await asyncio.to_thread(ui.click, device, "Завершить")
        while True:
            event = await asyncio.wait_for(hub.events.get(), 12)
            if event['id'] == call_id and event['kind'] == 'ended':
                break
        print(f"{'Outgoing' if android_calls else 'Incoming'} Android call: audio and video exchanged.", flush=True)
    finally:
        await hub.invoke('VideoEnd', call_id)
        await pc.close()
        await asyncio.gather(*consumers, return_exceptions=True)


class FirestoreHub:
    def __init__(self, process):
        self.process = process
        self.events = asyncio.Queue()
        self.pending = {}
        self.seq = 0
        self.active_call = None

    async def invoke(self, target, *args):
        if target in ('VideoStart', 'VideoAccept'): self.active_call = args[0]
        self.seq += 1
        key = str(self.seq)
        future = self.pending[key] = asyncio.get_running_loop().create_future()
        self.process.stdin.write((json.dumps(dict(id=key, method=target, args=args)) + "\n").encode())
        await self.process.stdin.drain()
        return await asyncio.wait_for(future, 20)

    async def listen(self):
        while line := await self.process.stdout.readline():
            frame = json.loads(line)
            if "event" in frame:
                await self.events.put(frame["event"])
            elif "fatal" in frame:
                error = RuntimeError(frame["fatal"])
                for future in self.pending.values():
                    if not future.done(): future.set_exception(error)
                raise error
            elif "id" in frame:
                future = self.pending.pop(frame["id"], None)
                if future is not None and not future.done():
                    if "error" in frame:
                        future.set_exception(RuntimeError(frame["error"]))
                    else:
                        future.set_result(frame.get("result"))


async def wait_call_event(hub, call_id, kind):
    async with asyncio.timeout(25):
        while True:
            event = await hub.events.get()
            if event.get('id') == call_id and event.get('kind') == kind:
                return


def wait_notification_removed(device):
    deadline = time.monotonic() + 15
    while time.monotonic() < deadline:
        dump = ui.shell(device, 'dumpsys', 'notification', '--noredact')
        if not re.search(r'NotificationRecord[^\n]*pkg=' + re.escape(ui.PACKAGE) + r'[^\n]*id=42\b', dump):
            return
        time.sleep(.3)
    raise AssertionError('Cancelled call is still ringing')


async def background_actions(hub, android, device, owner, lock_only=False):
    async def prepare(mode='deny'):
        await asyncio.to_thread(ui.shell, device, 'cmd', 'appops', 'set', '--user', owner,
                                ui.PACKAGE, 'USE_FULL_SCREEN_INTENT', mode)
        await asyncio.to_thread(terminate_background_process, device)
    try:
        if not lock_only:
            await prepare()
            call_id = str(uuid.uuid4())
            await hub.invoke('VideoStart', call_id, android)
            await asyncio.to_thread(notification_action, device, False)
            await wait_call_event(hub, call_id, 'ended')
            await asyncio.to_thread(wait_notification_removed, device)
            print('System decline ended the call without opening Flutter.', flush=True)

            await prepare()
            call_id = str(uuid.uuid4())
            await hub.invoke('VideoStart', call_id, android)
            await asyncio.to_thread(notification_action, device, None)
            await hub.invoke('VideoEnd', call_id)
            await asyncio.to_thread(wait_notification_removed, device)
            print('Caller cancellation stopped the ringing notification.', flush=True)

        await prepare('allow')
        await asyncio.to_thread(ui.shell, device, 'input', 'keyevent', 'KEYCODE_SLEEP')
        call_id = str(uuid.uuid4())
        await hub.invoke('VideoStart', call_id, android)
        await asyncio.to_thread(ui.displayed, device, 'Входящий видеозвонок')
        activity = await asyncio.to_thread(ui.shell, device, 'dumpsys', 'activity', 'activities')
        assert re.search(r'topResumedActivity=.*IncomingCallActivity', activity), 'Lock screen opened an unexpected activity'
        await asyncio.to_thread(ui.click, device, 'Отклонить')
        await wait_call_event(hub, call_id, 'ended')
        print('Locked phone showed the dedicated incoming screen; decline kept conversations closed.', flush=True)
    finally:
        await asyncio.to_thread(ui.shell, device, 'cmd', 'appops', 'set', '--user', owner,
                                ui.PACKAGE, 'USE_FULL_SCREEN_INTENT', 'default')
        await asyncio.to_thread(ui.shell, device, 'input', 'keyevent', 'KEYCODE_WAKEUP')
        await asyncio.to_thread(ui.shell, device, 'wm', 'dismiss-keyguard')


async def run_firebase(args):
    process = await asyncio.create_subprocess_exec(
        "node", os.path.join(os.path.dirname(__file__), "firebase_video_peer.mjs"),
        args.firebase_config, args.server, stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE)
    ready = json.loads(await asyncio.wait_for(process.stdout.readline(), 30))
    assert "ready" in ready, ready
    hub = FirestoreHub(process)
    listener = asyncio.create_task(hub.listen())
    try:
        device = args.device
        owner = (await asyncio.to_thread(ui.shell, device, 'am', 'get-current-user')).strip()
        await asyncio.to_thread(ui.launch, device, owner, cold=True)
        peer = await hub.invoke('MyNumber')
        print(f'Firebase peer: {peer}; Android foreground ready', flush=True)
        qr = await asyncio.to_thread(scan_invite, device)
        android = await hub.invoke('AcceptInvite', qr)
        print(f'QR accepted: Android {android}', flush=True)
        if args.actions_only or args.lock_only:
            await background_actions(hub, android, device, owner, lock_only=args.lock_only)
            await asyncio.to_thread(ui.launch, device, owner, cold=True)
            await asyncio.to_thread(ui.open_existing, device, str(peer))
            await asyncio.to_thread(ui.displayed, device, 'Входящий звонок · Отклонён')
            if not args.lock_only:
                await asyncio.to_thread(ui.displayed, device, 'Входящий звонок · Пропущен')
            print('Call history after cold start verified.', flush=True)
            return
        if args.background:
            await asyncio.to_thread(ui.shell, device, 'cmd', 'appops', 'set', '--user', owner,
                                    ui.PACKAGE, 'USE_FULL_SCREEN_INTENT', 'deny')
        try:
            await conversation(hub, android, device, android_calls=False, relay=args.relay,
                               background=args.background)
        finally:
            if args.background:
                await asyncio.to_thread(ui.shell, device, 'cmd', 'appops', 'set', '--user', owner,
                                        ui.PACKAGE, 'USE_FULL_SCREEN_INTENT', 'default')
        await asyncio.to_thread(ui.open_existing, device, str(peer))
        await conversation(hub, android, device, android_calls=True, relay=args.relay)
        for direction in ['Входящий', 'Исходящий']:
            pattern = re.compile(direction + r' звонок · \d+:\d{2}')
            await asyncio.to_thread(ui.wait_for, device, lambda node: pattern.search(ui.label(node)), direction)
        print('Both call directions have conversation durations in chat.', flush=True)
    finally:
        if hub.active_call is not None:
            try: await asyncio.wait_for(hub.invoke('VideoEnd', hub.active_call), 6)
            except Exception: pass
        listener.cancel()
        await asyncio.gather(listener, return_exceptions=True)
        process.terminate()
        await process.wait()


async def run(args):
    if args.firebase_config:
        return await run_firebase(args)
    ws_url = urlparse(args.server)._replace(scheme='ws' if args.server.startswith('http:') else 'wss', path='/direct').geturl()
    device = args.device
    await asyncio.to_thread(ui.foreground, device, 'current')
    await asyncio.to_thread(ui.displayed, device, 'На связи')
    async with websockets.connect(ws_url, additional_headers={'Authorization': 'Bearer ' + secrets.token_hex(32)}, proxy=None) as ws:
        hub = Hub(ws)
        await hub.send({'protocol': 'json', 'version': 1})
        assert (await ws.recv()).startswith('{}')
        tasks = [asyncio.create_task(hub.listen()), asyncio.create_task(hub.keepalive())]
        try:
            await hub.invoke('VideoReady')
            peer = await hub.invoke('MyNumber')
            qr = await asyncio.to_thread(scan_invite, device)
            android = await hub.invoke('AcceptInvite', qr)
            await asyncio.to_thread(ui.displayed, device, f'Абонент {peer}')
            await conversation(hub, android, device, android_calls=False, relay=args.relay)
            await asyncio.to_thread(ui.open_existing, device, str(peer))
            await conversation(hub, android, device, android_calls=True, relay=args.relay)
        finally:
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('device')
    parser.add_argument('--server', default='http://192.168.31.84:8787')
    parser.add_argument('--lock-only', action='store_true', help='Check only the dedicated incoming screen on the sleeping phone')
    parser.add_argument('--actions-only', action='store_true', help='Check ringtone, system decline, caller cancel and locked screen without media')
    parser.add_argument('--background', action='store_true', help='Kill the Android process normally, receive and accept a real FCM call')
    parser.add_argument('--firebase-config', help='Public Firebase Android configuration JSON; use direct Firestore signaling')
    parser.add_argument('--relay', action='store_true', help='Exchange only TURN relay candidates')
    asyncio.run(run(parser.parse_args()))
