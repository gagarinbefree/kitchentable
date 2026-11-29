import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';

Future<void> bindSubscriber(
  int number, {
  required String? currentUid,
  required Future<String?> Function() exchange,
}) async {
  final expected = number.toString();
  if (currentUid == expected) return;
  if (await exchange() != expected) {
    throw const FormatException('Firebase subscriber mismatch');
  }
}

Future<void> signInSubscriber(
  int number,
  Future<String> Function() token,
) async {
  final app = await Firebase.initializeApp(
    options: const FirebaseOptions(
      apiKey: String.fromEnvironment('KT_FIREBASE_API_KEY'),
      appId: String.fromEnvironment('KT_FIREBASE_APP'),
      messagingSenderId: String.fromEnvironment('KT_FIREBASE_SENDER'),
      projectId: String.fromEnvironment('KT_FIREBASE_PROJECT'),
    ),
  );
  final auth = FirebaseAuth.instanceFor(app: app);
  try {
    await bindSubscriber(
      number,
      currentUid: auth.currentUser?.uid,
      exchange: () async {
        if (auth.currentUser != null) await auth.signOut();
        final result = await auth.signInWithCustomToken(await token());
        return result.user?.uid;
      },
    );
  } on FormatException {
    await auth.signOut();
    rethrow;
  }
}
