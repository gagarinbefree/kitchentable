package com.example.kitchentable

import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.AtomicFile
import io.flutter.plugin.common.BinaryMessenger
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.KeyStore
import java.security.SecureRandom
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

fun registerMessagingKeys(messenger: BinaryMessenger, directory: File) {
    val channel = MethodChannel(
        messenger, "kitchentable/messaging-keys",
        io.flutter.plugin.common.StandardMethodCodec.INSTANCE,
        messenger.makeBackgroundTaskQueue()
    )
    channel.setMethodCallHandler { call, result ->
        val id = call.arguments as? String
        if (call.method != "open" || id == null || !id.matches(Regex("[a-f0-9]{64}"))) {
            result.notImplemented()
        } else {
            try {
                val seed = openSeed(directory, id)
                try {
                    result.success(seed)
                } finally {
                    seed.fill(0)
                }
            } catch (_: Exception) {
                result.error("key_storage", "Cannot open messaging key", null)
            }
        }
    }
}

@Synchronized
private fun openSeed(directory: File, id: String): ByteArray {
    val alias = "kt.x25519.v1.$id"
    val file = AtomicFile(File(directory, alias))
    val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
    val existing = store.getKey(alias, null) as? SecretKey
    if (file.baseFile.exists()) {
        val record = file.readFully()
        check(record.size == 12 + 32 + 16)
        cipher.init(Cipher.DECRYPT_MODE, checkNotNull(existing), GCMParameterSpec(128, record, 0, 12))
        return cipher.doFinal(record, 12, record.size - 12)
    }

    val key = existing ?: KeyGenerator.getInstance("AES", "AndroidKeyStore").run {
        init(KeyGenParameterSpec.Builder(alias, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
            .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
            .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
            .setKeySize(256)
            .build())
        generateKey()
    }
    cipher.init(Cipher.ENCRYPT_MODE, key)
    check(cipher.iv.size == 12)
    val seed = ByteArray(32).also { SecureRandom().nextBytes(it) }
    try {
        val record = cipher.iv + cipher.doFinal(seed)
        val stream = file.startWrite()
        try {
            stream.write(record)
            file.finishWrite(stream)
        } catch (error: Exception) {
            file.failWrite(stream)
            throw error
        }
        check(file.readFully().contentEquals(record))
        return seed
    } catch (error: Exception) {
        seed.fill(0)
        throw error
    }
}
