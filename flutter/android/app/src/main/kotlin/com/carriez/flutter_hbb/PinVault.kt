package com.carriez.flutter_hbb

import android.annotation.TargetApi
import android.content.Context
import android.hardware.biometrics.BiometricManager
import android.hardware.biometrics.BiometricManager.Authenticators.BIOMETRIC_STRONG
import android.hardware.biometrics.BiometricPrompt
import android.os.Build
import android.os.CancellationSignal
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyPermanentlyInvalidatedException
import android.security.keystore.KeyProperties
import android.util.Base64
import java.security.GeneralSecurityException
import java.security.KeyStore
import java.security.ProviderException
import java.security.UnrecoverableKeyException
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

// The reasons for which the vault stores or gives no PIN, as Dart knows them.
private const val CANCELLED = "cancelled"
private const val NONE_STORED = "none_stored"
private const val KEY_INVALID = "key_invalid"
private const val NOT_AVAILABLE = "not_available"

private const val KEYSTORE = "AndroidKeyStore"
private const val KEY_ALIAS = "pin_vault"

// The sizes of GCM in the Android Keystore: the vector that it makes anew for each
// encryption, in bytes, and the tag that shows whether a text was changed, in bits. 128
// is the longest tag there is; a shorter one is easier to forge.
private const val VECTOR_BYTES = 12
private const val TAG_BITS = 128

/**
 * Keeps the PIN of Windows Hello of each PC behind the finger of the phone's owner.
 *
 * The PINs lie encrypted in a preferences file of the app. Their key never leaves the
 * Android Keystore, and each single use of it needs a strong biometric. The key is lost as
 * soon as another finger is enrolled on the phone, and all PINs with it.
 *
 * [context] is the activity that is in front: Android shows its fingerprint prompt for no
 * other one.
 */
class PinVault(private val context: Context) {
    private val pins = context.getSharedPreferences("pin_vault", Context.MODE_PRIVATE)

    /**
     * Returns whether the phone can ask for a finger: it runs Android 11 or later, and a
     * strong biometric is enrolled.
     */
    fun isUsable(): Boolean =
        Build.VERSION.SDK_INT >= Build.VERSION_CODES.R &&
            context.getSystemService(BiometricManager::class.java)
                ?.canAuthenticate(BIOMETRIC_STRONG) == BiometricManager.BIOMETRIC_SUCCESS

    /** Returns whether a PIN of the PC with this [id] is stored. */
    fun has(id: String): Boolean = pins.contains(id)

    /** Deletes the PIN of the PC with this [id]. */
    fun forget(id: String) = pins.edit().remove(id).apply()

    /**
     * Stores a PIN after the finger, in the place of an older one.
     *
     * [arguments] has the `id` of the PC, its `pin`, and the texts that [askFinger] shows.
     * [stored] is called when the PIN is stored, otherwise [failed] with the reason:
     * `cancelled`, `key_invalid` or `not_available`.
     */
    fun store(arguments: Map<*, *>, stored: () -> Unit, failed: (String) -> Unit) =
        askFinger(arguments, failed, { it.init(Cipher.ENCRYPT_MODE, key() ?: newKey()) }) {
            val sealed = it.iv + it.doFinal((arguments["pin"] as String).toByteArray())
            pins.edit()
                .putString(arguments["id"] as String, Base64.encodeToString(sealed, Base64.NO_WRAP))
                .apply()
            stored()
        }

    /**
     * Gives the stored PIN of a PC after the finger.
     *
     * [arguments] has the `id` of the PC and the texts that [askFinger] shows. [done] gets
     * the PIN, or [failed] the reason: `none_stored`, `cancelled`, `key_invalid` or
     * `not_available`.
     */
    fun read(arguments: Map<*, *>, done: (String) -> Unit, failed: (String) -> Unit) {
        val stored = pins.getString(arguments["id"] as String, null) ?: return failed(NONE_STORED)
        val sealed = Base64.decode(stored, Base64.NO_WRAP)
        askFinger(arguments, failed, {
            // The PINs can come to another phone with a backup; their key cannot.
            val key = key() ?: throw KeyPermanentlyInvalidatedException()
            it.init(Cipher.DECRYPT_MODE, key, GCMParameterSpec(TAG_BITS, sealed, 0, VECTOR_BYTES))
        }) {
            done(String(it.doFinal(sealed, VECTOR_BYTES, sealed.size - VECTOR_BYTES)))
        }
    }

    /**
     * Shows the fingerprint prompt of Android and calls [use] with the cipher that the finger
     * has unlocked for one use.
     *
     * [texts] has the `title` of the prompt, the `text` below it and the word on its button,
     * `cancel`. [prepare] gives the cipher its key and its direction. [failed] gets the reason
     * when there is no such cipher.
     */
    @TargetApi(Build.VERSION_CODES.R)
    private fun askFinger(
        texts: Map<*, *>,
        failed: (String) -> Unit,
        prepare: (Cipher) -> Unit,
        use: (Cipher) -> Unit
    ) {
        if (!isUsable()) return failed(NOT_AVAILABLE)
        withKey(failed) {
            val cipher = Cipher.getInstance("AES/GCM/NoPadding").also(prepare)
            BiometricPrompt.Builder(context)
                .setTitle(texts["title"] as String)
                .setSubtitle(texts["text"] as String)
                .setNegativeButton(texts["cancel"] as String, context.mainExecutor) { _, _ ->
                    failed(CANCELLED)
                }
                .setAllowedAuthenticators(BIOMETRIC_STRONG)
                .build()
                .authenticate(
                    BiometricPrompt.CryptoObject(cipher),
                    CancellationSignal(),
                    context.mainExecutor,
                    object : BiometricPrompt.AuthenticationCallback() {
                        override fun onAuthenticationSucceeded(
                            result: BiometricPrompt.AuthenticationResult
                        ) = withKey(failed) { use(result.cryptoObject.cipher!!) }

                        override fun onAuthenticationError(code: Int, text: CharSequence?) =
                            failed(
                                when (code) {
                                    BiometricPrompt.BIOMETRIC_ERROR_USER_CANCELED,
                                    BiometricPrompt.BIOMETRIC_ERROR_CANCELED,
                                    BiometricPrompt.BIOMETRIC_ERROR_TIMEOUT -> CANCELLED
                                    else -> NOT_AVAILABLE
                                }
                            )
                    }
                )
        }
    }

    /**
     * Runs [step], which uses the key, and calls [failed] with the reason when the Keystore
     * refuses it.
     *
     * All PINs and the key are deleted only when the key is no longer valid. A cipher tells
     * that with a [KeyPermanentlyInvalidatedException], and the Keystore, when it is asked for
     * the key, with an [UnrecoverableKeyException] that has no cause. With a cause it is any
     * other error of the Keystore, which can be over at the next try: like all the rest, it
     * deletes nothing.
     */
    private fun withKey(failed: (String) -> Unit, step: () -> Unit) {
        try {
            step()
        } catch (e: GeneralSecurityException) {
            if (e is KeyPermanentlyInvalidatedException ||
                (e is UnrecoverableKeyException && e.cause == null)
            ) {
                pins.edit().clear().apply()
                // A key that cannot be deleted now is found invalid again at its next use.
                runCatching { keyStore().deleteEntry(KEY_ALIAS) }
                failed(KEY_INVALID)
            } else {
                failed(NOT_AVAILABLE)
            }
        } catch (e: ProviderException) {
            failed(NOT_AVAILABLE)
        }
    }

    private fun keyStore(): KeyStore = KeyStore.getInstance(KEYSTORE).apply { load(null) }

    private fun key(): SecretKey? = keyStore().getKey(KEY_ALIAS, null) as SecretKey?

    /** Makes the key. A PIN that is stored already belongs to a lost key, so it is deleted. */
    @TargetApi(Build.VERSION_CODES.R)
    private fun newKey(): SecretKey {
        pins.edit().clear().apply()
        val purposes = KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT
        val generator = KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, KEYSTORE)
        generator.init(
            KeyGenParameterSpec.Builder(KEY_ALIAS, purposes)
                .setKeySize(256)
                .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                .setUserAuthenticationRequired(true)
                // 0 seconds: one finger unlocks one use, and the next use needs the next finger.
                .setUserAuthenticationParameters(0, KeyProperties.AUTH_BIOMETRIC_STRONG)
                .setInvalidatedByBiometricEnrollment(true)
                .build()
        )
        return generator.generateKey()
    }
}
