FROM node:24-trixie
RUN apt-get update && apt-get install -y --no-install-recommends openjdk-21-jre-headless && rm -rf /var/lib/apt/lists/*
WORKDIR /work
COPY server/tests/FirestoreRules/package.json server/tests/FirestoreRules/package-lock.json ./
RUN npm ci --no-audit --no-fund
RUN npx firebase setup:emulators:firestore
COPY server/tests/FirestoreRules/firebase.json server/tests/FirestoreRules/rules.test.mjs server/tests/FirestoreRules/groups.test.mjs ./
COPY firestore.rules ./
ENV CI=true FIREBASE_CLI_DISABLE_TELEMETRY=1
CMD ["npm", "test"]
