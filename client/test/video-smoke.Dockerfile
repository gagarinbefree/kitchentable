FROM node:24-trixie
WORKDIR /work
COPY server/tests/FirestoreRules/package.json server/tests/FirestoreRules/package-lock.json ./
RUN npm ci --no-audit --no-fund
USER root
RUN apt-get update && apt-get install -y --no-install-recommends python3-venv adb && rm -rf /var/lib/apt/lists/*
RUN python3 -m venv /opt/video && /opt/video/bin/pip install --no-cache-dir aiortc==1.14.0 Pillow==12.0.0 zxing-cpp==2.3.0 websockets==15.0.1
COPY client/test/android_chat_smoke.py client/test/android_video_smoke.py client/test/firebase_video_peer.mjs /work/
ENV PATH="/opt/video/bin:$PATH"
ENV ADB_SERVER_SOCKET=tcp:127.0.0.1:15037
ENTRYPOINT ["python", "/work/android_video_smoke.py"]
